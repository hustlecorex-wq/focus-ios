# Focus for iPhone

A small browser that only lets you search for useful things. Every web search is checked by an AI
model before it loads, and a search whose only point is entertainment never shows a result. Google
and YouTube results show what is useful and hide the rest. YouTube Shorts and the feeds of TikTok,
Instagram, Facebook, X, Reddit and Pinterest stay shut.

This repository is a build mirror. The source lives in a private repository; only the files the
iPhone build needs are copied here, so GitHub's free Mac runners for public repositories can build
it. Nothing here holds a key or a token: signing material and the AI key are GitHub Actions secrets.

- `Focus/` the app (XcodeGen `project.yml`), its page script and the bundled rules
- `scripts/ci-build.sh` the build script the workflow runs
- `.github/workflows/ios.yml` started by hand only: compile, screens or testflight
