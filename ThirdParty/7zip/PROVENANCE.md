# Bundled archive engine

7-Zip 26.06, macOS arm64, published 2026-11-06. Download links were read from the official download page `https://www.7-zip.org/download.html`.

- Binary package: `https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac.tar.xz`
- Download SHA-256: `b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd`
- Corresponding source: `https://github.com/ip7z/7zip/releases/download/26.06/7z2606-src.tar.xz`
- Source SHA-256: `a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4`

The unmodified executable, license, and corresponding source archive are included in the app under `Contents/Resources/7zip/`. Build applies a local ad-hoc code signature to the copied executable. No system installation or runtime download is needed. See `License.txt` for the original LGPL/BSD/unRAR notices.

The application passes passwords through a private stdin pipe, not argv, environment variables, logs, or files. Every invocation is restricted by a macOS child-process sandbox to write only within its newly created staging directory; networking is denied. Paths and archive entries are checked before extraction and the result is checked again before publication. Archive data is never executed.
