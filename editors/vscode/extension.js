const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

exports.activate = async function (context) {
    const command = vscode.workspace.getConfiguration("squid").get("compilerPath");
    context.subscriptions.push(
        vscode.debug.registerDebugAdapterDescriptorFactory("squid", {
            createDebugAdapterDescriptor: () => new vscode.DebugAdapterExecutable(command, ["debug", "--dap"])
        }),
        // F5 without a launch.json: the file that is open.
        vscode.debug.registerDebugConfigurationProvider("squid", {
            resolveDebugConfiguration: (folder, config) => config.type ? config :
                { type: "squid", request: "launch", name: "Squid", program: "${file}", cwd: folder ? "${workspaceFolder}" : "${fileDirname}" }
        })
    );
    client = new LanguageClient("squid", "Squid", { command, args: ["lsp"] }, {
        documentSelector: [{ scheme: "file", language: "squid" }]
    });
    await client.start();
};

exports.deactivate = () => client?.stop();
