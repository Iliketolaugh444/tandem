from __future__ import annotations

import asyncio
import html
import json
import re
import urllib.parse
import urllib.request
from typing import Any


BROWSER_HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    ),
    "Accept-Language": "en-US,en;q=0.9",
}


def parse_view_count(raw: str) -> int:
    """Converts YouTube view count strings like '1.2 thousand views', '45K views',
    '2.4M views', '978 views', or 'No views' into exact integers for mathematical ranking."""
    s = raw.lower().strip()
    if not s or "no view" in s:
        return 0
    m = re.search(
        r"([\d,.]+)\s*(k|m|b|thousand|million|billion)?\s*view",
        s,
    )
    if not m:
        m = re.search(r"^([\d,.]+)\s*(k|m|b|thousand|million|billion)?$", s)
    if not m:
        return 0
    num_str = m.group(1).replace(",", "")
    try:
        val = float(num_str)
    except ValueError:
        return 0
    unit = (m.group(2) or "").lower()
    mult = {
        "k": 1_000,
        "thousand": 1_000,
        "m": 1_000_000,
        "million": 1_000_000,
        "b": 1_000_000_000,
        "billion": 1_000_000_000,
    }.get(unit, 1)
    return int(val * mult)


def _http_get_text(url: str, timeout: float = 8.0) -> str:
    req = urllib.request.Request(url, headers=BROWSER_HEADERS)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _extract_yt_initial_data(page_html: str) -> dict[str, Any] | None:
    m = re.search(r"var ytInitialData\s*=\s*(\{.*?\});</script>", page_html)
    if not m:
        return None
    try:
        return json.loads(m.group(1))
    except Exception:
        return None


def _extract_videos_from_yt_data(data: dict[str, Any], source_tab: str = "video") -> list[dict[str, Any]]:
    results: dict[str, dict[str, Any]] = {}

    def walk(node: Any) -> None:
        if isinstance(node, dict):
            # 1. Standard videoRenderer (Search & legacy channel grids)
            if "videoRenderer" in node:
                vr = node["videoRenderer"]
                vid = str(vr.get("videoId", ""))
                t_obj = vr.get("title", {})
                title = t_obj.get("simpleText", "") or "".join(r.get("text", "") for r in t_obj.get("runs", []))
                v_obj = vr.get("viewCountText", {})
                views_raw = v_obj.get("simpleText", "") or "".join(r.get("text", "") for r in v_obj.get("runs", []))
                owner = "".join(r.get("text", "") for r in vr.get("ownerText", {}).get("runs", []))
                if vid and title:
                    results[vid] = {
                        "video_id": vid,
                        "title": title,
                        "channel": owner,
                        "views_text": views_raw or "0 views",
                        "views": parse_view_count(views_raw),
                        "kind": "video",
                        "url": f"https://www.youtube.com/watch?v={vid}",
                    }

            # 2. Modern 2026 channel `/videos` lockupViewModel
            if "lockupViewModel" in node:
                lvm = node["lockupViewModel"]
                vid = str(lvm.get("contentId", ""))
                meta = lvm.get("metadata", {}).get("lockupMetadataViewModel", {})
                title = str(meta.get("title", {}).get("content", ""))
                blob = json.dumps(meta.get("metadata", {}))
                vm = re.search(r"([\d,.]+\s*(?:K|M|B|thousand|million|billion)?\s*views|No views)", blob, re.I)
                views_raw = vm.group(1) if vm else ""
                if len(vid) == 11 and title:
                    results[vid] = {
                        "video_id": vid,
                        "title": title,
                        "channel": "",
                        "views_text": views_raw or "0 views",
                        "views": parse_view_count(views_raw),
                        "kind": source_tab,
                        "url": f"https://www.youtube.com/watch?v={vid}",
                    }

            # 3. YouTube Shorts (`shortsLockupViewModel`) — parses `"Title, 1.2 thousand views - play Short"`
            if "shortsLockupViewModel" in node:
                sl = node["shortsLockupViewModel"]
                acc = str(sl.get("accessibilityText", ""))
                tap_blob = json.dumps(sl.get("onTap", {}))
                vm_id = re.search(r'"videoId"\s*:\s*"([a-zA-Z0-9_-]{11})"', tap_blob)
                if vm_id and acc:
                    vid = vm_id.group(1)
                    clean_acc = re.sub(r"\s*-\s*play Short\s*$", "", acc, flags=re.I)
                    views_raw = "0 views"
                    title = clean_acc
                    m_split = re.match(
                        r"^(.*),\s*([\d,.]+\s*(?:K|M|B|thousand|million|billion)?\s*views|No views)$",
                        clean_acc,
                        re.I,
                    )
                    if m_split:
                        title = m_split.group(1).strip()
                        views_raw = m_split.group(2).strip()
                    results[vid] = {
                        "video_id": vid,
                        "title": title,
                        "channel": "",
                        "views_text": views_raw,
                        "views": parse_view_count(views_raw),
                        "kind": "short",
                        "url": f"https://www.youtube.com/shorts/{vid}",
                    }

            for val in node.values():
                walk(val)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(data)
    return list(results.values())


def _resolve_youtube_channel_handle(query: str) -> str | None:
    q = query.strip()
    if q.startswith("@") and " " not in q:
        return q
    m = re.search(r"youtube\.com/(@[a-zA-Z0-9_.-]+)", q)
    if m:
        return m.group(1)

    search_url = f"https://www.youtube.com/results?search_query={urllib.parse.quote_plus(q)}"
    page = _http_get_text(search_url)
    data = _extract_yt_initial_data(page)
    if not data:
        return None

    found_handle: str | None = None

    def walk(node: Any) -> None:
        nonlocal found_handle
        if found_handle:
            return
        if isinstance(node, dict):
            if "channelRenderer" in node:
                cr = node["channelRenderer"]
                u = (
                    cr.get("navigationEndpoint", {})
                    .get("commandMetadata", {})
                    .get("webCommandMetadata", {})
                    .get("url", "")
                )
                if u.startswith("/@"):
                    found_handle = u.lstrip("/")
                    return
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(data)
    return found_handle


def _http_post_json(url: str, payload: dict[str, Any], timeout: float = 8.0) -> dict[str, Any] | None:
    raw = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=raw,
        headers={**BROWSER_HEADERS, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", errors="replace"))


def _extract_grid_and_chip_tokens(yt_data: dict[str, Any]) -> list[str]:
    """Extracts `chipBarViewModel` chip tokens (specifically `Popular` = chip[1] on YouTube `/videos` & `/shorts`)
    plus the first grid `continuationItemRenderer` token so channels with >48 Shorts/Videos always surface
    their true all-time highest-viewed uploads!"""
    chip_tokens: list[str] = []
    page_continuations: list[str] = []

    def walk(node: Any) -> None:
        if isinstance(node, dict):
            # 1. Chip bar filter tokens (Latest / Popular / Oldest)
            if "chipBarViewModel" in node:
                chips = node["chipBarViewModel"].get("chips") or []
                for idx, ch in enumerate(chips):
                    cvm = ch.get("chipViewModel", {})
                    # Extract chip label if available; chip index 1 is always "Popular" on YouTube channels
                    label_txt = json.dumps(cvm.get("text", "")).lower()
                    tok = (
                        cvm.get("tapCommand", {})
                        .get("innertubeCommand", {})
                        .get("continuationCommand", {})
                        .get("token", "")
                    )
                    if tok and ("popular" in label_txt or idx == 1):
                        chip_tokens.insert(0, tok)
            # 2. Classic chipCloudChipRenderer (older layout fallback)
            if "chipCloudChipRenderer" in node:
                ccr = node["chipCloudChipRenderer"]
                label_txt = json.dumps(ccr.get("text", "")).lower()
                tok = (
                    ccr.get("navigationEndpoint", {})
                    .get("continuationCommand", {})
                    .get("token", "")
                )
                if tok and "popular" in label_txt:
                    chip_tokens.insert(0, tok)
            # 3. RichGrid next-page continuation token (exclude engagement/description panels)
            if "richGridRenderer" in node:
                for item in node["richGridRenderer"].get("contents") or []:
                    tok = (
                        item.get("continuationItemRenderer", {})
                        .get("continuationEndpoint", {})
                        .get("continuationCommand", {})
                        .get("token", "")
                    )
                    if tok:
                        page_continuations.append(tok)
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for x in node:
                walk(x)

    walk(yt_data)
    # Query Popular chip token first, plus first page continuation if needed
    seen: set[str] = set()
    ordered: list[str] = []
    for t in chip_tokens + page_continuations[:1]:
        if t and t not in seen:
            seen.add(t)
            ordered.append(t)
    return ordered


async def lookup_youtube_videos(
    channel_or_query: str,
    mode: str = "channel_most_viewed",
    include_shorts: bool = True,
    open_top_in_browser: bool = True,
) -> dict[str, Any]:
    """Zero-quota YouTube channel & search analyzer.
    Checks BOTH `/videos` and `/shorts` for a channel (including YouTube's InnerTube `Popular` sort chip
    and grid continuations so channels with >48 uploads return their true all-time #1 video/Short!),
    ranks every upload numerically by view count, and optionally opens the #1 result directly in the browser!"""
    q = channel_or_query.strip()
    if not q:
        return {"success": False, "error": "channel_or_query is required."}

    def _blocking_fetch() -> dict[str, Any]:
        if mode in ("channel_most_viewed", "channel_latest") or q.startswith("@"):
            handle = _resolve_youtube_channel_handle(q)
            if handle:
                all_items: dict[str, dict[str, Any]] = {}
                tabs = ["videos", "shorts"] if include_shorts else ["videos"]
                for tab in tabs:
                    src_kind = "short" if tab == "shorts" else "video"
                    try:
                        page = _http_get_text(f"https://www.youtube.com/{handle}/{tab}")
                        yt = _extract_yt_initial_data(page)
                        if not yt:
                            continue
                        for item in _extract_videos_from_yt_data(yt, source_tab=src_kind):
                            existing = all_items.get(item["video_id"])
                            if existing is None or item["views"] >= existing["views"]:
                                item["channel"] = handle
                                all_items[item["video_id"]] = item

                        # When looking for `most_viewed`, ALSO query the `Popular` chip token via InnerTube browse!
                        if mode == "channel_most_viewed":
                            for tok in _extract_grid_and_chip_tokens(yt):
                                try:
                                    browse_data = _http_post_json(
                                        "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false",
                                        {
                                            "context": {
                                                "client": {
                                                    "clientName": "WEB",
                                                    "clientVersion": "2.20250101.00.00",
                                                    "hl": "en",
                                                    "gl": "US",
                                                }
                                            },
                                            "continuation": tok,
                                        },
                                    )
                                    if browse_data:
                                        for item in _extract_videos_from_yt_data(browse_data, source_tab=src_kind):
                                            existing = all_items.get(item["video_id"])
                                            if existing is None or item["views"] >= existing["views"]:
                                                item["channel"] = handle
                                                all_items[item["video_id"]] = item
                                except Exception:
                                    continue
                    except Exception:
                        continue

                items = list(all_items.values())
                if mode == "channel_most_viewed":
                    items.sort(key=lambda x: x["views"], reverse=True)
                return {
                    "success": bool(items),
                    "resolved_channel": handle,
                    "total_indexed": len(items),
                    "top_videos": items[:10],
                }

        # Fallback: general YouTube search (with view-count sort when `most_viewed` requested)
        sp = "&sp=CAM%253D" if "most_viewed" in mode else ""
        search_url = f"https://www.youtube.com/results?search_query={urllib.parse.quote_plus(q)}{sp}"
        page = _http_get_text(search_url)
        yt = _extract_yt_initial_data(page)
        items = _extract_videos_from_yt_data(yt) if yt else []
        if "most_viewed" in mode:
            items.sort(key=lambda x: x["views"], reverse=True)
        return {
            "success": bool(items),
            "resolved_channel": None,
            "total_indexed": len(items),
            "top_videos": items[:10],
        }

    result = await asyncio.to_thread(_blocking_fetch)
    top_list = result.get("top_videos") or []
    if open_top_in_browser and top_list:
        top_url = top_list[0]["url"]
        proc = await asyncio.create_subprocess_exec("/usr/bin/open", top_url)
        await proc.communicate()
        result["opened_url"] = top_url
    return result


async def search_web_zero_quota(query: str, open_top_in_browser: bool = False) -> dict[str, Any]:
    """Zero-API-quota live web search via DuckDuckGo HTML endpoint + clean snippet extraction."""
    q = query.strip()
    if not q:
        return {"success": False, "error": "Empty query."}

    def _fetch_ddg() -> list[dict[str, str]]:
        url = f"https://html.duckduckgo.com/html/?q={urllib.parse.quote_plus(q)}"
        page = _http_get_text(url)
        hits: list[dict[str, str]] = []
        for m in re.finditer(
            r'<a[^>]+class="result__a"[^>]+href="([^"]+)"[^>]*>(.*?)</a>',
            page,
            re.S | re.I,
        ):
            raw_href, raw_title = m.group(1), m.group(2)
            clean_title = html.unescape(re.sub(r"<[^>]+>", "", raw_title)).strip()
            parsed = urllib.parse.urlparse(html.unescape(raw_href))
            qs = urllib.parse.parse_qs(parsed.query)
            real_url = qs.get("uddg", [html.unescape(raw_href)])[0]
            if real_url.startswith("//"):
                real_url = "https:" + real_url
            if clean_title and real_url.startswith("http"):
                hits.append({"title": clean_title, "url": real_url})
            if len(hits) >= 8:
                break
        return hits

    try:
        hits = await asyncio.to_thread(_fetch_ddg)
    except Exception as exc:
        return {"success": False, "error": str(exc)}

    opened = None
    if open_top_in_browser:
        if hits:
            opened = hits[0]["url"]
        else:
            # Open real Google Search directly in the user's default browser so AutonomousNavigator can read/click results
            opened = f"https://www.google.com/search?q={urllib.parse.quote_plus(q)}"
        proc = await asyncio.create_subprocess_exec("/usr/bin/open", opened)
        await proc.communicate()

    return {
        "success": bool(hits) or bool(opened),
        "query": q,
        "opened_url": opened,
        "results": hits,
    }
