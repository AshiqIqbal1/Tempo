package config

import (
	"errors"
	"os"
	"strings"
	"testing"
	"time"
)

// C6: TEMPO_SCAN_INTERVAL sets how often the library is scanned on a schedule.
func TestScanIntervalDefaultsToSixHours(t *testing.T) {
	cfg, err := Load(env(map[string]string{"MUSIC_DIR": t.TempDir()}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.ScanInterval != 6*time.Hour {
		t.Errorf("ScanInterval = %v, want 6h", cfg.ScanInterval)
	}
}

func TestScanIntervalIsConfigurable(t *testing.T) {
	for in, want := range map[string]time.Duration{
		"30m":      30 * time.Minute,
		" 12h ":    12 * time.Hour,
		"1h30m":    90 * time.Minute,
		"1m":       time.Minute,
		"0":        0,
		"off":      0,
		"OFF":      0,
		"disabled": 0,
	} {
		cfg, err := Load(env(map[string]string{"MUSIC_DIR": t.TempDir(), "TEMPO_SCAN_INTERVAL": in}))
		if err != nil {
			t.Errorf("TEMPO_SCAN_INTERVAL=%q: %v", in, err)
			continue
		}
		if cfg.ScanInterval != want {
			t.Errorf("TEMPO_SCAN_INTERVAL=%q gave %v, want %v", in, cfg.ScanInterval, want)
		}
	}
}

func TestScanIntervalRejectsNonsense(t *testing.T) {
	for _, in := range []string{"soon", "6", "-1h", "10s", "1.5", "6 hours"} {
		_, err := Load(env(map[string]string{"MUSIC_DIR": t.TempDir(), "TEMPO_SCAN_INTERVAL": in}))
		if err == nil || !strings.Contains(err.Error(), "TEMPO_SCAN_INTERVAL") || !strings.Contains(err.Error(), in) {
			t.Errorf("TEMPO_SCAN_INTERVAL=%q: error %v, want one that names the variable and the value", in, err)
		}
	}
}

// The README configuration table lists the variable, with its default.
func TestREADMEConfigurationTableListsTheScanInterval(t *testing.T) {
	b, err := os.ReadFile("../../../README.md")
	if errors.Is(err, os.ErrNotExist) {
		t.Skip("README.md is not next to the backend folder")
	}
	if err != nil {
		t.Fatal(err)
	}
	_, rest, ok := strings.Cut(string(b), "\n### Configuration\n")
	if !ok {
		t.Fatal("README.md has no Configuration section")
	}
	section, _, _ := strings.Cut(rest, "\n### ")
	for _, line := range strings.Split(section, "\n") {
		if strings.HasPrefix(line, "| `TEMPO_SCAN_INTERVAL` |") {
			if !strings.Contains(line, "6h") {
				t.Errorf("the README row %q does not give the 6h default", line)
			}
			return
		}
	}
	t.Error("the README configuration table has no row for TEMPO_SCAN_INTERVAL")
}
