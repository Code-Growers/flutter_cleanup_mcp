# Example Project for Flutter Cleanup MCP

This example project comes with intentional unused code to demonstrate the capabilities of the `flutter_cleanup_mcp` server.

## Contents

- `unused_code.txt`: Dart code with various unused elements (imports, private functions, classes, fields, locals). It is kept as text, so the project has no analyzer warnings until you add it.
- `lib/main.dart`: Standard Flutter counter app.

## Testing the MCP Server

1. **Configure MCP**: Ensure your MCP client is pointing to the `flutter_cleanup_mcp` server.
2. **Connect**: Open this folder in your IDE.
3. **Add the unused code**: Run `cp unused_code.txt lib/unused_code.dart` in this folder.
4. **Run Tools**: Use the MCP tools to find unused code in this project.
    - `get_unused_all`: Should return a list of unused items from `lib/unused_code.dart`.
    - Try `get_unused_imports`, `get_unused_local_variables`, etc.
5. **Clean Up**: You can use an AI agent to automatically remove the unused code identified by the server. Delete `lib/unused_code.dart` when you are done.
