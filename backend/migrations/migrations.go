// Package migrations contains the PostgreSQL baseline with the original API data model.
package migrations

import _ "embed"

//go:embed 001_baseline.sql
var Baseline string

//go:embed 002_accounts_recommendations.sql
var AccountsRecommendations string

//go:embed 003_persistent_sessions.sql
var PersistentSessions string
