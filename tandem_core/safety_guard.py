from __future__ import annotations

import re
from dataclasses import dataclass


@dataclass(frozen=True)
class SafetyVerdict:
    requires_confirmation: bool
    risk_level: str  # "low" | "high" | "critical"
    reason: str = ""
    summary: str = ""
    preview: str = ""


HIGH_RISK_SHELL_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\brm\s+(-[a-zA-Z]*r[a-zA-Z]*f|-[a-zA-Z]*f[a-zA-Z]*r|--recursive)\b"), "Recursive/forced file deletion"),
    (re.compile(r"\bsudo\b"), "Privileged superuser execution"),
    (re.compile(r"\bdiskutil\s+(erase|partitionDisk|apfs\s+delete)"), "Disk formatting or volume deletion"),
    (re.compile(r"\bdd\s+if="), "Raw block-device write"),
    (re.compile(r"\bmkfs\b"), "Filesystem formatting"),
    (re.compile(r"\bgit\s+push\s+.*(-f|--force)\b"), "Force-pushing Git history"),
    (re.compile(r"\bgit\s+reset\s+--hard\b"), "Destructive Git working-tree reset"),
    (re.compile(r"\b(shutdown|reboot|halt)\b"), "System power state change"),
    (re.compile(r"\bsecurity\s+find-(generic|internet)-password\b"), "macOS Keychain secret extraction"),
    (re.compile(r"curl\s+.*\|\s*(sh|bash|zsh)\b"), "Piping remote script directly into shell"),
]

HIGH_RISK_UI_LABELS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\b(buy\s+now|place\s+order|complete\s+purchase|pay\s+\$?\d+|checkout\s+now)\b", re.I), "Financial transaction or checkout click"),
    (re.compile(r"\b(delete\s+account|erase\s+all|empty\s+trash|permanently\s+delete|terminate\s+instance)\b", re.I), "Irreversible deletion UI trigger"),
    (re.compile(r"\b(publish\s+to\s+production|deploy\s+production)\b", re.I), "Production deployment trigger"),
]

HIGH_RISK_APPLESCRIPT_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\bempty\s+the\s+trash\b", re.I), "Emptying macOS Trash"),
    (re.compile(r"\bdo\s+shell\s+script\b.*with\s+administrator\s+privileges", re.I), "Administrator privilege escalation"),
    (re.compile(r"\bdelete\s+(every|file|folder)\b", re.I), "AppleScript bulk file deletion"),
]


class SafetyGuard:
    """Deterministic pre-execution safety shield.
    Intercepts destructive commands and high-stakes UI clicks BEFORE execution,
    triggering Tandem's `[ENTER] AUTHORIZE / [ESC] ABORT` HUD prompt even in Ghost Mode."""

    @staticmethod
    def evaluate_shell(command: str) -> SafetyVerdict:
        cmd = command.strip()
        for pattern, reason in HIGH_RISK_SHELL_PATTERNS:
            if pattern.search(cmd):
                return SafetyVerdict(
                    requires_confirmation=True,
                    risk_level="critical",
                    reason=reason,
                    summary=f"Shell command flagged: {reason}",
                    preview=cmd[:240],
                )
        return SafetyVerdict(requires_confirmation=False, risk_level="low")

    @staticmethod
    def evaluate_applescript(script: str) -> SafetyVerdict:
        s = script.strip()
        for pattern, reason in HIGH_RISK_APPLESCRIPT_PATTERNS:
            if pattern.search(s):
                return SafetyVerdict(
                    requires_confirmation=True,
                    risk_level="high",
                    reason=reason,
                    summary=f"AppleScript flagged: {reason}",
                    preview=s[:240],
                )
        return SafetyVerdict(requires_confirmation=False, risk_level="low")

    @staticmethod
    def evaluate_ui_interaction(label_or_text: str) -> SafetyVerdict:
        text = label_or_text.strip()
        if not text:
            return SafetyVerdict(requires_confirmation=False, risk_level="low")
        for pattern, reason in HIGH_RISK_UI_LABELS:
            if pattern.search(text):
                return SafetyVerdict(
                    requires_confirmation=True,
                    risk_level="high",
                    reason=reason,
                    summary=f"Sensitive UI Target: '{text[:80]}'",
                    preview=text[:200],
                )
        return SafetyVerdict(requires_confirmation=False, risk_level="low")
