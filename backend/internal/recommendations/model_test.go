package recommendations

import (
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"testing"
)

func fixture(t *testing.T, change func(*Model)) string {
	t.Helper()
	m := Model{Format: "oleniy-artist-ranker-v1", License: "owned-or-permitted", Names: []string{"Artist A", "Artist B"}, Artists: [][]float64{{1, 2}, {-1, 1}}, W: [][]float64{{0.5}, {-0.25}}, B: []float64{0.1}, Q: []float64{0.75}, Bias: []float64{0.2, -0.1}}
	if change != nil {
		change(&m)
	}
	path := filepath.Join(t.TempDir(), "model.json")
	raw, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path, raw, 0600); err != nil {
		t.Fatal(err)
	}
	return path
}
func TestScoreMatchesExportedNumpyFormula(t *testing.T) {
	m, err := Load(fixture(t, nil), false)
	if err != nil {
		t.Fatal(err)
	}
	got := m.Score([]float64{0.3, -0.4}, 0)
	// uv=(.3,-.8), hidden=tanh(.3*.5 + -.8*-.25 + .1)
	want := (-0.5)/math.Sqrt(2) + 0.75*math.Tanh(0.45) + 0.2
	if math.Abs(got-want) > 1e-12 {
		t.Fatalf("%g != %g", got, want)
	}
}
func TestLicenseAndDimensions(t *testing.T) {
	p := fixture(t, func(m *Model) { m.License = "noncommercial-research" })
	if _, err := Load(p, false); err == nil {
		t.Fatal("research model silently enabled")
	}
	if _, err := Load(p, true); err != nil {
		t.Fatal(err)
	}
	p = fixture(t, func(m *Model) { m.Artists[0] = []float64{1} })
	if _, err := Load(p, false); err == nil {
		t.Fatal("accepted broken embeddings")
	}
	p = fixture(t, func(m *Model) { m.Q = nil })
	if _, err := Load(p, false); err == nil {
		t.Fatal("accepted broken MLP")
	}
}
func TestFallbackAndDeterminism(t *testing.T) {
	c := []Candidate{{ID: "a", Artist: "Artist A"}, {ID: "b", Artist: "Artist B"}, {ID: "c", Artist: "Unknown"}}
	var empty *Model
	if got := empty.Rank(c, nil); len(got) != 3 || got[0].ID != "a" {
		t.Fatal(got)
	}
	m, err := Load(fixture(t, nil), false)
	if err != nil {
		t.Fatal(err)
	}
	profile := map[string]float64{"artist a": 5, "artist b": -8}
	before, _ := json.Marshal(m.Rank(c, profile))
	for range 30 {
		after, _ := json.Marshal(m.Rank(c, profile))
		if string(before) != string(after) {
			t.Fatal("unstable map accumulation")
		}
	}
	if got := m.Rank(c, profile); got[len(got)-1].ID != "b" {
		t.Fatal(got)
	}
	if Key("  Артист — Ёж! ") != "артист ёж" {
		t.Fatal(Key("  Артист — Ёж! "))
	}
}

func TestRealExportAgainstNumpyGolden(t *testing.T) {
	path := os.Getenv("OLENIY_MODEL_GOLDEN")
	if path == "" {
		t.Skip("set OLENIY_MODEL_GOLDEN to the locally exported NumPy comparison")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var golden struct {
		Model string `json:"model"`
		Cases []struct {
			Profile []float64 `json:"profile"`
			Artist  int       `json:"artist"`
			Score   float64   `json:"score"`
		} `json:"cases"`
	}
	if err = json.Unmarshal(raw, &golden); err != nil {
		t.Fatal(err)
	}
	model, err := Load(golden.Model, true)
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range golden.Cases {
		if diff := math.Abs(model.Score(item.Profile, item.Artist) - item.Score); diff > 1e-5 {
			t.Fatal("Go/NumPy inference mismatch", diff)
		}
	}
}
