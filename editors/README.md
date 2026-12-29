# Squid in an editor

Run `zig build` at the repository root and put `zig-out/bin` on the editor's
`PATH`. The server speaks LSP over stdio. Open a `.sq` file to start it.

## VS Code

From this directory run `cd vscode && npm install && code --extensionDevelopmentPath="$PWD" ../..`.
For a regular install, run `npx @vscode/vsce package` in `vscode`, then
**Extensions → Install from VSIX**. Set `squid.compilerPath` to the absolute
path to `squidc` if VS Code doesn't inherit your shell's path.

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
```
