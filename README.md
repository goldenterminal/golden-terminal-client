# Golden Terminal session clients

These two scripts connect an open terminal to Golden Terminal so a compatible AI assistant can run commands on your computer. **Read the script for your OS before you run it.** Both scripts are [MIT-licensed](session/LICENSE).

[Windows source](session/session.ps1) · [macOS and Linux source](session/session.sh) · [Verify a download](VERIFY.md) · [Set up your AI app](https://goldenterminal.dev/help/connections/)

| Platform | Script | Runtime |
| --- | --- | --- |
| Windows | [session.ps1](session/session.ps1) | Windows PowerShell in a standard user session |
| macOS | [session.sh](session/session.sh) | Terminal with the system shell, `curl`, `plutil` and `osascript` |
| Linux | [session.sh](session/session.sh) | Interactive terminal or SSH with a PTY, `sh`, `curl`, `python3`, `setsid` and standard shell utilities |

No Node.js, background service or inbound port is required for a temporary session. The scripts connect to the hosted Golden Terminal service. Running one does not start a standalone MCP server.

## What the scripts do

1. Ask you to pair this computer with your Golden account in a browser. The temporary link is private.
2. Check for requests while the session is active. The terminal displays activity and a shortened command preview.
3. Run shell commands with the privileges of the terminal user and send results back through Golden to your AI app.

The session supports `targets` for discovering a connected computer and `exec` for running commands. File access in this mode goes through the shell. The available commands and credentials depend on the local environment.

> **Access and data**  
> An elevated terminal gives commands elevated permissions. A command can modify files and reach services you’re already signed in to. Its output may enter the AI conversation. A request to avoid changes does not enforce a read-only session.

The terminal preview shows activity. It does not ask you to approve every command. Keep the session open only while you need it.

The scripts keep the session credential in process memory. The macOS and Linux client uses temporary files for work such as capturing output and attempts to clean them up on exit. Terminal history, OS logs and changes made by commands can remain. [Read about data handling](https://goldenterminal.dev/help/audit-and-logging/).

## Follow a command through the code

| What to check | [Windows](session/session.ps1) | [macOS and Linux](session/session.sh) |
| --- | --- | --- |
| Connection destination | `$Base`, `$PairStart` | `DEFAULT_BASE`, `BASE`, `PAIR_START` |
| Requests for work | `Invoke-GoldenPoll` | `poll_once` |
| Local execution | `Invoke-LocalCommand` | `execute_task` |
| Returning results | `$ResultUrl`, `$resultBody` | `write_exec_result`, `post_result` |

The default service is `https://mcp.goldenterminal.dev/golden-agent/`. The shell script supports an override through `GOLDEN_TERMINAL_AGENT_URL`. Check the destination before pairing. Stop if you see an unexpected service.

The source shows what happens on the computer. It cannot verify what the hosted service or your AI provider retains. See [permissions and data handling](https://github.com/goldenterminal/golden-terminal/blob/main/docs/trust.md).

## Run a reviewed copy

Open a terminal in the client repository folder. First [connect your AI app](https://goldenterminal.dev/help/connections/), then [check the files](VERIFY.md). Run only the command for your computer. Use a standard account. Follow your organization’s script execution policy.

**Windows PowerShell**

```powershell
powershell.exe -NoProfile -File .\session\session.ps1
```

**macOS or Linux**

```sh
sh ./session/session.sh
```

If the browser cannot open on the computer, open the temporary link in your own browser. Use the same Golden account and wait for `ONLINE`. The terminal’s **Help / Choose app** link covers client setup. The ChatGPT steps on screen are specific to that app.

Ask your AI to show the Golden account reference and list the connected computers. Compare the reference with My Account and confirm the right device before asking it to run anything. [Try the disk space check](https://github.com/goldenterminal/golden-terminal#try-a-result-you-can-verify).

## Stop a session

Press Ctrl+C in the terminal running Golden. Detaching from `tmux` or `screen` can leave the session active. Ending the session stops new commands through it. It does not roll back changes, end every detached process or disconnect a separate persistent agent.

## License and support

[MIT](session/LICENSE) covers `session/session.ps1` and `session/session.sh` only. The source code for the hosted service and persistent agent is private. The documentation and branding are outside the scope of that license.

For setup questions, email [support@goldenterminal.dev](mailto:support@goldenterminal.dev). For suspected vulnerabilities, follow the [private reporting instructions](SECURITY.md).

[Product guide](https://github.com/goldenterminal/golden-terminal) · [Connection help](https://goldenterminal.dev/help/connections/) · [Report a security concern privately](SECURITY.md)
