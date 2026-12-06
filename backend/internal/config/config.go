package config

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
)

type Config struct {
	DatabaseURL      string
	MediaRoot        string
	ImportKey        string
	Address          string
	MaxUploadBytes   int64
	RecommenderModel string
	AllowResearch    bool
	TrustProxy       bool
	AuthRateLimit    int
	MetricsAddress   string
	MetricsTokenFile string
}

func Load() (Config, error) {
	c := Config{DatabaseURL: os.Getenv("DATABASE_URL"), ImportKey: os.Getenv("IMPORT_KEY"), Address: os.Getenv("HTTP_ADDR")}
	c.RecommenderModel = os.Getenv("RECOMMENDER_MODEL")
	c.AllowResearch = os.Getenv("RECOMMENDER_ALLOW_RESEARCH") == "true"
	c.TrustProxy = os.Getenv("TRUST_PROXY") == "true"
	c.MetricsAddress = os.Getenv("METRICS_ADDR")
	c.MetricsTokenFile = os.Getenv("METRICS_TOKEN_FILE")
	if c.MetricsAddress != "" && !filepath.IsAbs(c.MetricsTokenFile) {
		return c, fmt.Errorf("METRICS_TOKEN_FILE must be an absolute secret-file path when metrics are enabled")
	}
	c.AuthRateLimit = 20
	if raw := os.Getenv("AUTH_REQUESTS_PER_MINUTE"); raw != "" {
		limit, errRate := strconv.Atoi(raw)
		if errRate != nil || limit < 1 || limit > 1000 {
			return c, fmt.Errorf("AUTH_REQUESTS_PER_MINUTE must be 1..1000")
		}
		c.AuthRateLimit = limit
	}
	if c.DatabaseURL == "" {
		return c, fmt.Errorf("DATABASE_URL is required; run scripts/configure.py first")
	}
	if c.Address == "" {
		c.Address = ":8000"
	}
	root := os.Getenv("MEDIA_ROOT")
	if root == "" {
		root = "./data/media"
	}
	var err error
	c.MediaRoot, err = filepath.Abs(root)
	if err != nil {
		return c, err
	}
	if raw := os.Getenv("MAX_UPLOAD_MB"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n < 0 || n > (1<<63-1)/(1024*1024) {
			return c, fmt.Errorf("invalid MAX_UPLOAD_MB")
		}
		c.MaxUploadBytes = n * 1024 * 1024
	}
	return c, nil
}
