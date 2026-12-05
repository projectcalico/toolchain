module fixture

go 1.27.4

// go-re2 v1.6.0 is what gateway/coraza-wasm links: later releases dropped the
// prebuilt wasm archives that TinyGo needs. Bump it only with coraza-wasm.
require (
	github.com/wasilibs/go-libinjection v0.5.0
	github.com/wasilibs/go-re2 v1.6.0
)

require (
	github.com/corazawaf/libinjection-go v0.3.7 // indirect
	github.com/magefile/mage v1.17.2 // indirect
	github.com/tetratelabs/wazero v1.12.0 // indirect
	golang.org/x/sys v0.50.0 // indirect
)
