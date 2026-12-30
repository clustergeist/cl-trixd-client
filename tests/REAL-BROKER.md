# Real-broker Lode pipeline test

This optional integration test runs a scripted Autolith agent through the Lode, client adapter, real broker and a local HTTPS upstream. It checks body-secret injection and response filtering, then locks a profile during a held write and checks the ambiguous-write result and single upstream request. It uses synthetic credentials only.

Run from the project root in a fresh Autolith Lisp worker:

```lisp
(load "tests/lode-real-broker-pipeline.lisp")
```

For Autolith's `lisp.eval` tool, choose a new worker with `repl: "trixd-real-broker"` and pass `forms: ["(load \"tests/lode-real-broker-pipeline.lisp\")"]`. Run from the project workspace.

A successful run prints `REAL BROKER AGENT PIPELINE PASSED` and returns `T`. The runner is separate from the normal ASDF test suites.

Prerequisites: a sibling `../clustergeist-broker` checkout with its ASDF dependencies available, the Autolith runtime and its dependencies, SBCL on Linux, `openssl`, `mktemp`, `libssl.so.3`, a writable `/run/user/<uid>` and `/tmp`, and permission to create local Unix and loopback TCP sockets. The sibling checkout supplies `tests/broker-fixture.lisp`. The test creates temporary certificates, sockets and settings and removes them on completion. Use a fresh worker because the fixture temporarily redefines a broker test helper.

Verified with sibling broker revision `40f8ee8f0b351a855d7c1b44f4df89c013244373`. Check out that revision in `../clustergeist-broker` for the same broker implementation and fixture.

## Shipped definition test

In a fresh worker, run the supplied definition against a real broker and a synthetic HTTPS password-login upstream:

```lisp
(load "tests/broker-definition-live.lisp")
```

Expect `Shipped definition live broker test passed.` The test checks login, bearer injection, named Luna secret response filtering, header removal, encoded-path rejection before forwarding and uncovered plaintext pass-through. It uses the sibling broker fixture and the prerequisites above. Run it with broker revision `8ff8fa6690972b2d269ef64634d2f499ff26392e` or a compatible later version. The broker ASDF test also parses the shipped file and checks its configured paths and selectors:

```lisp
(asdf:load-asd (truename "../clustergeist-broker/clustergeist-broker.asd"))
(asdf:load-asd (truename "cl-trixd-client.asd"))
(asdf:test-system "cl-trixd-client/broker")
```
