# Project instructions (Arkiver)

## Git
- Never add a `Co-Authored-By: Claude ...` trailer (or any Claude/Anthropic attribution) to commit messages. The user is the only author.
- Do not add "Generated with Claude Code" lines to pull request descriptions.
- Commit with the user's own git identity; never override author or committer.
- Do not commit or push unless asked.

## Project
- SwiftUI iPhone app + share extension. The Xcode project is generated from `project.yml`; run `xcodegen generate` after adding or removing files.
- Do not use Instagram's private API; only public reel/embed pages and the user's own in-app web session.
- Never type the user's credentials.
- Keep `HANDOFF.md` out of git (it holds device identifiers).
