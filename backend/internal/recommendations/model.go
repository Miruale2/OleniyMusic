// Package recommendations performs bounded CPU-only inference of the NumPy
// artist tower and MLP. App profiles are folded in from consented artist events;
// this cold-start adapter is NOT the known-dataset-user evaluation protocol.
package recommendations

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"sort"
	"strings"
	"unicode"
)

type Model struct {
	Format        string      `json:"format"`
	License       string      `json:"license"`
	TrainingPairs int         `json:"training_pairs"`
	DatasetSHA256 string      `json:"dataset_sha256"`
	Names         []string    `json:"artist_names"`
	Artists       [][]float64 `json:"artists"`
	W             [][]float64 `json:"W"`
	B             []float64   `json:"b"`
	Q             []float64   `json:"q"`
	Bias          []float64   `json:"artist_bias"`
	index         map[string]int
}
type Candidate struct {
	ID     string `json:"id"`
	Artist string `json:"artist"`
}
type Result struct {
	ID    string  `json:"id"`
	Score float64 `json:"score"`
}

func Key(value string) string {
	return strings.Join(strings.FieldsFunc(strings.ToLower(value), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) }), " ")
}
func finite(values []float64) bool {
	for _, v := range values {
		if math.IsNaN(v) || math.IsInf(v, 0) || math.Abs(v) > 1e6 {
			return false
		}
	}
	return true
}
func Load(path string, allowResearch bool) (*Model, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if info.Size() > 32<<20 {
		return nil, errors.New("model exceeds 32 MiB")
	}
	var model Model
	decoder := json.NewDecoder(io.LimitReader(f, 32<<20))
	decoder.DisallowUnknownFields()
	if err = decoder.Decode(&model); err != nil {
		return nil, err
	}
	if decoder.Decode(new(any)) != io.EOF {
		return nil, errors.New("trailing model data")
	}
	if model.Format != "oleniy-artist-ranker-v1" {
		return nil, errors.New("unsupported model format")
	}
	if model.License != "owned-or-permitted" && !(model.License == "noncommercial-research" && allowResearch) {
		return nil, errors.New("research model requires explicit RECOMMENDER_ALLOW_RESEARCH=true; otherwise use permitted training data")
	}
	n := len(model.Artists)
	d := len(model.W)
	h := len(model.B)
	if n < 1 || n > 20000 || d < 1 || d > 64 || h < 1 || h > 64 || len(model.Names) != n || len(model.Bias) != n || len(model.Q) != h {
		return nil, errors.New("invalid model dimensions")
	}
	if !finite(model.Bias) || !finite(model.Q) || !finite(model.B) {
		return nil, errors.New("nonfinite model")
	}
	model.index = map[string]int{}
	for i, row := range model.Artists {
		if len(row) != d || !finite(row) {
			return nil, errors.New("invalid artist embeddings")
		}
		key := Key(model.Names[i])
		if _, exists := model.index[key]; key != "" && !exists {
			model.index[key] = i
		}
	}
	for _, row := range model.W {
		if len(row) != h || !finite(row) {
			return nil, errors.New("invalid MLP weights")
		}
	}
	return &model, nil
}
func (m *Model) Score(profile []float64, artist int) float64 {
	hidden := append([]float64(nil), m.B...)
	dot := 0.0
	for j, u := range profile {
		v := u * m.Artists[artist][j]
		dot += v
		for k := range hidden {
			hidden[k] += v * m.W[j][k]
		}
	}
	score := dot/math.Sqrt(float64(len(profile))) + m.Bias[artist]
	for k, v := range hidden {
		score += math.Tanh(v) * m.Q[k]
	}
	return score
}
func (m *Model) Rank(candidates []Candidate, preferences map[string]float64) []Result {
	results := make([]Result, len(candidates))
	for i, item := range candidates {
		results[i] = Result{ID: item.ID, Score: 1 - float64(i)/float64(max(1, len(candidates)))}
		if preferences[Key(item.Artist)] < 0 {
			results[i].Score -= 1
		}
	}
	if len(preferences) == 0 {
		return results
	}
	if m == nil {
		sort.SliceStable(results, func(i, j int) bool { return results[i].Score > results[j].Score })
		return results
	}
	profile := make([]float64, len(m.W))
	weight := 0.0
	// Sort keys so map iteration never changes floating-point accumulation.
	keys := make([]string, 0, len(preferences))
	for key := range preferences {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, name := range keys {
		w := math.Max(-20, math.Min(20, preferences[name]))
		if idx, ok := m.index[Key(name)]; ok {
			for j, v := range m.Artists[idx] {
				profile[j] += v * w
			}
			weight += math.Abs(w)
		}
	}
	if weight == 0 {
		sort.SliceStable(results, func(i, j int) bool { return results[i].Score > results[j].Score })
		return results
	}
	for j := range profile {
		profile[j] /= weight
	}
	for i, item := range candidates {
		if idx, ok := m.index[Key(item.Artist)]; ok {
			results[i].Score += 0.35 * math.Tanh(m.Score(profile, idx))
		}
	}
	sort.SliceStable(results, func(i, j int) bool { return results[i].Score > results[j].Score })
	return results
}
