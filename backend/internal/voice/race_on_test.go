//go:build race

package voice

// raceEnabled is true when the tests run with the race detector, which makes
// them several times slower.
const raceEnabled = true
