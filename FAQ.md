# FAQ

**What is NexGenVideo?**

An open-source, AI-native video editor for macOS. You and your agent work on the same timeline: the agent scripts, generates, and edits through the same tool layer you use. NexGenVideo is a fork of Palmier Pro, continued as an autonomous project — no accounts, no hosted backend.

**Is it free?**

The editor is free and open source (GPLv3). Generative features use your own provider accounts, by API key (fal.ai, Runway, ElevenLabs, Marble) or by sign-in (Higgsfield, OpenArt) — you pay those providers directly, only for what you generate. The in-app agent normally runs through Claude Code on your Claude subscription; direct use with your own Anthropic API key is also supported.

**How does the AI integration work?**

Three surfaces:

1. **In-app agent** — chat with `@`-references to your media, driving the timeline through the editor's tools.
2. **MCP server** — while the app is open it serves MCP at `http://127.0.0.1:19789/mcp`; connect Claude Code, Claude Desktop, Cursor, or Codex and drive the editor from outside.
3. **Format plugins** — packs like `musicvideo` add structured production workflows (analysis → treatment → storyboard → shotlist → render) on top of the editor.

**Which generation models are supported?**

The catalog covers image, video, audio, upscaling, and 3D-world models. It shows only models available through providers you activated in Settings → Providers, whether by API key, sign-in, or MCP.

**How does the Higgsfield sign-in work?**

In Settings → Providers, choose **Sign in** for Higgsfield and sign in to your Higgsfield account in the browser; there is no API key or URL to enter. NexGenVideo identifies itself to the provider's sign-in with its [Client ID Metadata Document](pages/oauth/client-metadata.json) wherever the provider advertises support for it, and uses Dynamic Client Registration only with a provider that does not. OpenArt signs in the same way. A sign-in from an earlier version keeps working until the provider rejects it; then sign in again in Settings → Providers.

**Do I need an account?**

No NexGenVideo account: there is no NexGenVideo login and no hosted service. Provider keys and sign-ins live in your macOS Keychain; projects are local `.ngv` packages.

**What platforms does it support?**

The latest released macOS (currently macOS 26) on Apple Silicon. Compatibility with older macOS releases is not maintained.
