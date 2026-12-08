# BeamDisc client

Flutter app for Windows, Linux and Android. It plays discs through a patched
libmpv (see `../patches`); build it with the scripts in `../build`.

`flutter test` runs the unit tests. `test/disc_smoke_test.dart` plays real
discs from a running server and only runs when `BEAMDISC_SERVER` is set.
