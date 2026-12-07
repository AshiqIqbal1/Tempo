//go:build race

package db

// raceEnabled is true when the tests run under the race detector, which makes
// timing assertions several times slower.
const raceEnabled = true
