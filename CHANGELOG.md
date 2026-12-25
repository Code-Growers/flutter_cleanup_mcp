## 0.0.4

- Security: projects are now analyzed without their analyzer plugins, so the tools no longer run plugin code from the analyzed project. The results do not change, because the tools never return plugin diagnostics.
- **Action needed on Dart SDKs before 3.12**: they cannot turn plugins off, so the tools return an error there. Upgrade Dart, or start the server with `--allow-analyzer-plugins` if you trust every project you analyze.
- An analysis is stopped after 10 minutes or 64 MB of output, and only one runs at a time.
- Tools return the reason when an analysis fails, instead of a general error.

## 0.0.3

- Bump libraries. Mainly `mcp_dart` to 2.

## 0.0.2

- Update setup steps.

## 0.0.1

- Initial release.
- Added `AnalyzeService` to interface with `dart analyze`.
- Implemented MCP tools: `get_unused_all`, `get_unused_imports`, `get_unused_fields`, `get_unused_local_variables`, `get_unused_elements`.
