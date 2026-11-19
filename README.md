# VSLite

VSLite is a lightweight macOS workspace for terminals, web pages, and local files. Split a window into rows and columns to keep each Telegram agent conversation next to the shell where you check its work.

![VSLite with two fictional Telegram agent conversations above two live terminals running a sample build and tests](docs/images/agent-workspace.png)

*Actual VSLite window with two local demo pages representing fictional Telegram sessions. Both terminal commands ran against sample projects.*

## Build and run

Install Xcode or the Xcode Command Line Tools with Swift 6.2 or newer, then run:

```sh
git clone https://github.com/ashleytechhk/vslite.git
cd vslite
./build.sh
open VSLite.app
```

The app targets macOS 13 or later and has been tested on Apple Silicon. The first build downloads the dependencies.

## Try the agent workspace

1. Open a Browser panel with **⌘B**, visit Telegram Web, and select an agent conversation. Use another Browser panel for a second conversation. Browser panels share VSLite's WebKit login session.
2. Open a Terminal panel for each project with **⌘T**. Drag a panel by its title to an edge of another panel to split the workspace there. Drag the divider to resize that group.
3. Use **⇧⌘F** for a file browser in the active terminal's directory. Quit with **⌘Q** to save the layout, browser URLs, and terminal directories for the next launch. Each terminal starts a fresh shell.

Built with AppKit, WebKit, and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). VSLite is available under the [MIT License](LICENSE).
