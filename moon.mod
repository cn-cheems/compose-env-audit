name = "cn-cheems/compose-env-audit"

version = "0.1.0"

readme = "README.md"

repository = "https://github.com/cn-cheems/compose-env-audit"

license = "Apache-2.0"

description = "Offline CI audit for container environment bindings in Compose deployments."

preferred_target = "wasm"

supported_targets = "+wasm+wasm-gc+js+native"

import {
  "moonbitlang/async@0.22.5",
  "moonbit-community/yaml@0.0.10",
}
