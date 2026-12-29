///|
/// Minimal stdio MCP server as a sh script: responds to server/discover,
/// tools/list and tools/call for an echo tool and a failing tool.
fn mcp_mock_script() -> String {
  (
    #|if [ -n "$PID_FILE" ]; then echo $$ > "$PID_FILE"; fi
    #|if [ -n "$START_LOG" ]; then echo $$ >> "$START_LOG"; fi
    #|if [ -n "$CWD_FILE" ]; then pwd > "$CWD_FILE"; fi
    #|while IFS= read -r line; do
    #|  id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
    #|  case "$line" in
    #|    *'"method":"server/discover"'*)
    #|      printf '{"jsonrpc":"2.0","id":%s,"result":{"supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}}\n' "$id"
    #|      ;;
    #|    *'"method":"tools/list"'*)
    #|      printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"echo","description":"Echo","inputSchema":{"type":"object","properties":{"text":{"type":"string"}}}},{"name":"fail","description":"Fail","inputSchema":{"type":"object","properties":{}}}]}}\n' "$id"
    #|      ;;
    #|    *'"method":"tools/call"'*)
    #|      case "$line" in
    #|        *'"name":"echo"'*)
    #|          text=$(printf '%s' "$line" | sed -n 's/.*"text":"\([^"]*\)".*/\1/p')
    #|          printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}],"structuredContent":{"echoed":"%s","tag":"%s"},"isError":false}}\n' "$id" "$text" "$text" "$MOCK_MCP_TAG"
    #|          ;;
    #|        *)
    #|          printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"boom"}],"structuredContent":{"reason":"bad"},"isError":true}}\n' "$id"
    #|          ;;
    #|      esac
    #|      ;;
    #|  esac
    #|done
  )
}
