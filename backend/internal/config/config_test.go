package config

import (
	"path/filepath"
	"testing"
)

func TestPrivateMetricsConfigurationRequiresExplicitSecretFile(t *testing.T) {
	t.Setenv("DATABASE_URL", "postgres://test:test@127.0.0.1/test")
	t.Setenv("METRICS_ADDR", "")
	t.Setenv("METRICS_TOKEN_FILE", "")
	if _, err := Load(); err != nil {
		t.Fatal(err)
	}
	t.Setenv("METRICS_ADDR", ":9108")
	if _, err := Load(); err == nil {
		t.Fatal("metrics enabled without secret")
	}
	t.Setenv("METRICS_TOKEN_FILE", "relative-token")
	if _, err := Load(); err == nil {
		t.Fatal("relative secret path accepted")
	}
	path := filepath.Join(t.TempDir(), "token")
	t.Setenv("METRICS_TOKEN_FILE", path)
	config, err := Load()
	if err != nil || config.MetricsTokenFile != path || config.MetricsAddress != ":9108" {
		t.Fatal("valid explicit configuration rejected", err)
	}
}
