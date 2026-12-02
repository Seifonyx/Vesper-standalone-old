# Alcyone

A music player for iPhone that plays your own music, your servers, radio and podcasts through its own sound engine
(equalizer, reverb, speed, bass, 8D), and shows your Spotify library next to it. Named after the brightest star of the
Pleiades, in Taurus: it grew out of [TaurusX](https://github.com/Seifonyx/TaurusX), which keeps working inside Spotify.

## Install

Each build is an IPA on the [releases page](https://github.com/Seifonyx/Alcyone/releases). Install it with
LiveContainer, SideStore or AltStore. Pre-releases are test builds; a full release is one confirmed on a phone.

## How it is built

- The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- Every push to `main` or `test/*` is built and tested on a Mac (`harness/ci.sh`): unit tests (`Tests/`) and UI tests
  (`UITests/`) on an iOS 26 simulator, plus the phone build. Screenshots the UI tests take are kept on the
  `harness-shots` branch.
- The keeper (`harness/keeper.sh`, `.github/workflows/keeper.yml`) keeps a Mac so pushes are built at once.
- On `main`, a new `version.txt` becomes a pre-release with `whats-new.md`'s notes for it. It is made a full release
  only after it is confirmed on a phone:
  `gh release edit v<version> -R Seifonyx/Alcyone --prerelease=false --latest`
