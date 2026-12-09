# zlib for Windows

Windows has no system zlib, so the Windows build compiles its own: these are the files of zlib 1.3.1
(https://zlib.net, `zlib-1.3.1.tar.gz`, SHA-256 `9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23`)
that inflating and deflating need, unchanged. The gz* file functions are left out. On macOS and Linux the package
uses the system's zlib (`Sources/CZlib`) and these files aren't built.

zlib is under the zlib license (see `LICENSE`).
