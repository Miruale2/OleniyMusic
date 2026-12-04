// Package migrations contains the baseline shared with the former SQLAlchemy schema.
package migrations

import _ "embed"

//go:embed 001_baseline.sql
var Baseline string
