# Chipmunk

**Development attribution:** Every single Claude Code contributions to Chipmunk are made using my locally hosted AI models. Claude Code is the tool used to work with those models.

Chipmunk is a local-first AI workspace in development. The idea is to run models on your own computer and pick up the same conversation from your other devices.

## Why I started Chipmunk

I downloaded local models and connected them to Claude Desktop on my Mac Studio. I liked the interface and wanted to use the Studio for everyday questions and coding, but my setup felt fragile. From my MacBook, working over SSH meant managing a tunnel and a separate CLI setup. I couldn't reliably pick up the same conversation across the desktop app, terminal, and phone.

Web search was another sticking point. I got a separate search tool working in one chat, but I still had to troubleshoot which tool the app would use when I asked an ordinary question. I started Chipmunk because I wanted my local models and conversations to feel like one workspace, whether I was at my Studio, on my laptop, or away from my desk.

## Building and running the macOS app

Prerequisites: macOS with full Xcode installed. The SwiftUI app and the
Swift Testing suite need Xcode; Command Line Tools alone are not enough
to build the app or run `swift test`. Verified locally with Xcode 27.3 /
Swift 6.4.4 on macOS 27.3 (arm64). A running oMLX server is only needed
for live chat (default endpoint `http://127.0.0.1:8000`) — it is not
required to build, test, or package the app.

From a clean checkout:

```bash
swift build
swift test
./Tools/make-app.sh
open .build/out/Chipmunk.app
```

`swift test` runs the `ChipmunkCore` unit tests and the `ChipmunkApp`
chat orchestration tests.
`./Tools/make-app.sh` builds a debug `Chipmunk.app` bundle in
`.build/out/`; pass `release` for a release build. Conversations are
stored as one JSON file per session in
`~/Library/Application Support/Chipmunk/sessions`.

There is no GitHub Actions CI for this repository: verification is done
with the local build, test, and packaging checks above.

The original Stage-0 Node/web prototype is still in the repository
(`package.json`, `src/`, `public/`) and is preserved for reference; it
has not been replaced. Its tests run with `npm test`.

## License

[MIT](LICENSE)
