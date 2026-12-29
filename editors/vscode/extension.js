const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

exports.activate = async function () {
    const command = vscode.workspace.getConfiguration("squid").get("compilerPath");
    client = new LanguageClient("squid", "Squid", { command, args: ["lsp"] }, {
        documentSelector: [{ scheme: "file", language: "squid" }]
    });
    await client.start();
};

exports.deactivate = () => client?.stop();
