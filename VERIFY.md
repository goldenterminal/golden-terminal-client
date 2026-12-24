# Check the exact file before you run it

[SHA256SUMS](SHA256SUMS) lists the two client scripts in this checkout. A matching digest establishes that your local file has the same bytes as the file the digest describes. A digest from the same untrusted download cannot authenticate its publisher.

1. Start with the official Golden Terminal client repository. Select the revision you mean to use and review the script at that revision.
2. Get the corresponding `SHA256SUMS` from that trusted revision. Check the file path and compare the entire digest.
3. If a digest differs, stop. Check the version, line endings and encoding. The Windows file includes a UTF-8 byte order mark. Do not edit the file or regenerate the expected digest just to make the check pass.

## Check a local copy

Run these checks from the root of the client repository. They read local files and do not start a session.

**Windows PowerShell**  
Compare the printed hash with the entry ending in `session/session.ps1`. Hexadecimal letter case does not matter.

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\session\session.ps1 | Select-Object -ExpandProperty Hash
Get-Content -LiteralPath .\SHA256SUMS
```

**macOS**

```sh
shasum -a 256 -c SHA256SUMS
```

**Linux**

```sh
sha256sum -c SHA256SUMS
```

On macOS and Linux both entries should report `OK` when you have the complete checkout.

After inspection, [run the exact local file you checked](README.md). If you cannot explain a mismatch, do not run the file and [report it privately](SECURITY.md). Include the platform and the two digests. Leave credentials and sign-in links out of the report.

## Compare the official downloads

The setup page offers commands that download and run the scripts immediately. For inspection, use the direct links below and save the file in a **separate, empty directory**. Do not overwrite the checkout or edit the downloaded file.

| Platform | Download | Print the hash in the download directory |
| --- | --- | --- |
| Windows | [session.ps1](https://mcp.goldenterminal.dev/golden-agent/session.ps1) | `Get-FileHash -Algorithm SHA256 -LiteralPath .\session.ps1` |
| macOS | [session.sh](https://mcp.goldenterminal.dev/golden-agent/session.sh) | `shasum -a 256 session.sh` |
| Linux | [session.sh](https://mcp.goldenterminal.dev/golden-agent/session.sh) | `sha256sum session.sh` |

On 24 December 2026, both downloads matched this [checksum list](SHA256SUMS). This is a dated comparison. Check the bytes again when you download a file. A matching digest does not constitute an independent security audit or a digital signature.
