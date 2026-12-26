# Contributing & Feedback Policy for Tandem

Thank you for checking out **Tandem**! We actively welcome community feedback, bug reports, and creative ideas to push open-source macOS hands-free computer use forward.

## 1. Sharing Feedback, Bugs & Feature Ideas (Preferred Starting Point!)
The best way to help improve Tandem is by opening an issue on **[GitHub Issues](https://github.com/Iliketolaugh444/tandem/issues)**:
* **🐛 Bug Reports:** Tell us what command you tried, which app/browser was open, and paste the relevant lines from Tandem's **`LIVE NEURAL & REFLEX STREAM`** (*never include any API key or personal credentials*).
* **💡 Feature & Custom App MCP Ideas:** Share new macOS apps, creative workflows, or HUD ideas you would love Tandem to support.

## 2.Maintainer-Reviewed Code Policy
To keep Tandem secure, fast, and reliable for every macOS user (especially because Tandem drives local Accessibility, ScreenCaptureKit, and filesystem tools):
* Direct pushes to `main` are restricted solely to the repository owner (**[@Iliketolaugh444](https://github.com/Iliketolaugh444)**).
* **Open an Issue First:** Before spending time writing a large Pull Request, please open an Issue to propose the change so we can discuss whether it fits Tandem's roadmap and architecture.
* **Security & Test Verification:** Every proposed Pull Request undergoes line-by-line maintainer review and automated test verification (`pytest` + zero-warning `swift build -c release`) before any merge decision is made.
