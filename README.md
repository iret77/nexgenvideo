<div align="center">

<img src="./assets/nexgen-splash.png" alt="NexGenVideo" width="820" />

# NexGenVideo

**The video editor built for AI.**

<a href="https://github.com/iret77/nexgenvideo/releases/download/dev-latest/NexGenVideo.dmg">
  <img src="./assets/macos-badge.png" alt="Download NexGenVideo for macOS" width="180" />
</a>

<sub><i>Requires the latest released macOS (currently macOS 26) on Apple Silicon</i></sub>

<a href="https://discord.com/invite/SMVW6pKYmg"><img src="https://img.shields.io/badge/Join-Discord-5865F2?style=flat&logo=discord&logoColor=white" alt="Join Discord" /></a>

</div>

---

NexGenVideo is an open source video editor for Mac. You and your agent can generate and edit videos together inside the timeline.

### Swift-native video editor

We built NexGenVideo from scratch with Swift. The north star is Premiere Pro, with our take on integrating AI into the workflow.

### Built-in Generative AI

Generate videos and images with SOTA models like Seedance, Kling, Nano Banana Pro inside the timeline editor.

### Integrates with your agents

Connects your Claude/Codex/Cursor via MCP, or use the in-app agent to work on the same project together.

## Format packs

NexGenVideo ships with the editor, the generation providers, and a native generic
production engine (`NexGenEngine`, compiled into the app). **Format packs** add
structured workflows on top. Music Video starts with a track, optional lyrics,
project setup and approved audio analysis, followed by optional existing story,
identity and style material. Creative planning, visual Storyboard and Animatic lead
to shot planning, References, pre-render review and Takes. The shared editing,
postproduction and export workspaces remain available throughout.

Packs ship as signed `.ngvpack`
bundles outside the app. Activating a catalog pack downloads it on demand and binds
its exact version to that project. Existing projects keep their pinned pack;
upgrading uses an explicit Recovery copy. After an upgrade, story and identity
intake offers verified material from the previous workflow for explicit reuse.
Generic editing and export also work without a format pack or generation.

The joint disk image includes Musicvideo 0.6.0 as a separate `.ngvpack` beside
NexGenVideo. Copy the app to Applications, launch it, and choose **File → Install
Format Pack…** to select the pack from the disk image. Opening the pack directly
also starts installation. The installer verifies the bundle before placing its
immutable version beside existing packs. New projects check the online catalog
and retain a newer usable installed version; existing project pins stay unchanged.

Learn how packs plug in — and how to add your own — in the
**[format pack standard](docs/PLUGIN_STANDARD.md)**.

## Production knowledge

The production workflows follow the ai-film-production knowledge. A production started now
pins revision 3.6.0 to its project; a project without a pin stays on 3.1.1 with unchanged
behavior and prompts, and opening a project never changes its pin. In a 3.6.0 project the
app records the prompting technique from the approved Brief and Production Design. Video prompts carry camera and
continuity directions only with a recorded reason, and every video and image prompt run in the
project carries a Render Slate. Details: **[production knowledge revisions](docs/production-knowledge/README.md)**.

## MCP server

When the app is open, it exposes an MCP server at `http://127.0.0.1:19789/mcp` via HTTP. The endpoint supports the sessionless MCP 2026-07-28 request format and the earlier initialize-based format used by existing clients. To connect:

**Claude Code**
```bash
claude mcp add --transport http nexgen http://127.0.0.1:19789/mcp
```

**Codex**
```bash
codex mcp add nexgen --url http://127.0.0.1:19789/mcp
```

**Cursor**

The easiest way is go inside the app `Help` -> `MCP Instructions` -> `Install in Cursor`, or install manually by adding this to `~/.cursor/mcp.json`:

```
{
  "mcpServers": {
    "nexgen": {
      "type": "http",
      "url": "http://127.0.0.1:19789/mcp"
    }
  }
}
```

**Claude Desktop**

We bundle a [mcpb](https://github.com/modelcontextprotocol/mcpb) with the app that allows a one click install Desktop Extension on Claude Desktop. Go to `Help` -> `MCP Instructions` -> `Install in Claude Desktop`

## FAQ

**Is NexGenVideo fully open source?**

Yes — the whole app is open source: editor, MCP server, and agent chat. Generation runs through third-party providers (fal.ai, Runway, Higgsfield, …) that you connect with your own API keys or a sign-in to your provider account; only those providers' models are external.

**Is it free?**

The editor is free. You can download it with no login required, and use it as a video editor like CapCut or Adobe Premiere. You can also use the MCP server for free, and start experimenting using Claude Code/Desktop or Cursor to interact with your timeline editor.

Generative AI features use your own provider API keys or provider sign-in — no NexGenVideo account or login.

**What platforms does it support?**

The latest released macOS (currently macOS 26) on Apple Silicon only. NexGenVideo intentionally adopts useful
new platform APIs without maintaining compatibility with older macOS releases.

See [FAQ.md](FAQ.md) for more.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md)

## Community &amp; Support

- **Discord:** Join the community on **[Discord](https://discord.com/invite/SMVW6pKYmg)**.
- **Feedback &amp; Support:** Create a [Github Issue](https://github.com/iret77/nexgenvideo/issues).

## Star History

<a href="https://www.star-history.com/?type=date&repos=iret77%2Fnexgenvideo">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=iret77/nexgenvideo&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=iret77/nexgenvideo&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=iret77/nexgenvideo&type=date&legend=top-left" />
 </picture>
</a>

## License

NexGenVideo is a fork of Palmier Pro, open source under [GPLv3](LICENSE).

Copyright (C) 2026 Palmier, Inc. and the NexGenVideo contributors.
