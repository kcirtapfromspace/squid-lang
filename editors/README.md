# Squid in an editor

Run `zig build` at the repository root and put `zig-out/bin` on the editor's
`PATH`. The server speaks LSP over stdio. Open a `.sq` file to start it.

## VS Code

From this directory run `cd vscode && npm install && code --extensionDevelopmentPath="$PWD" ../..`.
For a regular install, run `npx @vscode/vsce package` in `vscode`, then
**Extensions → Install from VSIX**. Set `squid.compilerPath` to the absolute
path to `squidc` if VS Code doesn't inherit your shell's path.

F5 debugs the file that is open. For arguments, or a folder with several files, let **Run and Debug** create a
`launch.json`:

```json
{
  "type": "squid",
  "request": "launch",
  "name": "Squid",
  "program": "${workspaceFolder}/src/main.sq",
  "args": ["--port", "8080"],
  "cwd": "${workspaceFolder}"
}
```

The program's output is in the debug console. A line typed there goes to the program while it runs, and is
evaluated while it is stopped.

## Zed

Zed needs a language extension to register Squid and its server. This
repository doesn't ship one. In a Zed extension, associate `sq` with
`Squid`, register a `squid` language server for it in `extension.toml`,
and return `squidc` with arguments `["lsp"]` from `language_server_command`.
Install it with **zed: install dev extension**.

## Neovim 0.11+

In `init.lua`:

```lua
vim.filetype.add({ extension = { sq = "squid" } })
vim.lsp.config("squid", {
  cmd = { "squidc", "lsp" },
  filetypes = { "squid" },
  root_markers = { "squid.toml", ".git" },
})
vim.lsp.enable("squid")
```

With [nvim-dap](https://github.com/mfussenegger/nvim-dap) for the debugger:

```lua
local dap = require("dap")
dap.adapters.squid = { type = "executable", command = "squidc", args = { "debug", "--dap" } }
dap.configurations.squid = {
  { type = "squid", request = "launch", name = "This file", program = "${file}", cwd = "${workspaceFolder}" },
}
```

## Helix

In `~/.config/helix/languages.toml`:

```toml
[language-server.squid]
command = "squidc"
args = ["lsp"]

[[language]]
name = "squid"
scope = "source.squid"
file-types = ["sq"]
roots = ["squid.toml"]
comment-token = "//"
language-servers = ["squid"]

[language.debugger]
name = "squid"
transport = "stdio"
command = "squidc"
args = ["debug", "--dap"]

[[language.debugger.templates]]
name = "program"
request = "launch"
completion = [{ name = "file", completion = "filename" }]
args = { program = "{0}" }
```
