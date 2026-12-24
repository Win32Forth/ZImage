package httpapi

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"zimage/helper/internal/vectors"
)

type vectorBody struct {
	Model  string `json:"model"`
	Dim    int    `json:"dim"`
	Vector string `json:"vector"`
	Folder string `json:"folder"`
	Limit  int    `json:"limit"`
}

type vectorMatch struct {
	UID   string  `json:"uid"`
	Score float64 `json:"score"`
}

// indexPending lists stills that already have a thumbnail and no vector for this model.
// The open folder is the caller's filter. An empty folder is the whole library.
func (s *Server) indexPending(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method"})
		return
	}
	if s.Catalog == nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "catalog"})
		return
	}
	model := r.URL.Query().Get("model")
	if !vectors.ValidModel(model) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "model"})
		return
	}
	folder, err := vectors.CleanFolder(r.URL.Query().Get("folder"))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "folder"})
		return
	}
	limit, err := queryLimit(r.URL.Query().Get("limit"), vectors.MaxPending)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "limit"})
		return
	}
	query := `
		SELECT a.uid
		FROM assets a
		WHERE a.thumb_rel IS NOT NULL AND a.thumb_rel != ''
		  AND a.missing = 0
		  AND a.media_class IN ('image', 'raw')
		  AND COALESCE(a.placement, 'active') != 'purged'
		  AND NOT EXISTS (
		    SELECT 1 FROM asset_vectors v WHERE v.asset_id = a.id AND v.model = ?
		  )`
	args := []any{model}
	if folder != "" {
		query += ` AND (a.rel_path = ? OR substr(a.rel_path, 1, ?) = ?)`
		args = append(args, folder, len(folder)+1, folder+"/")
	}
	query += ` ORDER BY a.capture_time IS NULL, a.capture_time DESC, a.uid LIMIT ?`
	args = append(args, limit)
	rows, err := s.Catalog.Read.Query(query, args...)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	defer rows.Close()
	uids := []string{}
	for rows.Next() {
		var uid string
		if err := rows.Scan(&uid); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
			return
		}
		uids = append(uids, uid)
	}
	if err := rows.Err(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"model": model, "uids": uids})
}

// assetVector stores one unit vector for one model. A second put for the same pair replaces it.
func (s *Server) assetVector(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPut {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method"})
		return
	}
	if s.Catalog == nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "catalog"})
		return
	}
	var body vectorBody
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "body"})
		return
	}
	if !vectors.ValidModel(body.Model) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "model"})
		return
	}
	values, err := vectors.Unpack(body.Dim, body.Vector)
	if err != nil || vectors.Normalize(values) != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "vector"})
		return
	}
	uid := r.PathValue("uid")
	var id int64
	err = s.Catalog.Read.QueryRow(`SELECT id FROM assets WHERE uid = ?`, uid).Scan(&id)
	if err == sql.ErrNoRows {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not_found"})
		return
	}
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	now := time.Now().UTC().Format(time.RFC3339)
	_, err = s.Catalog.Write.Exec(`
		INSERT INTO asset_vectors (asset_id, model, dim, vector, updated_at)
		VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(asset_id, model) DO UPDATE SET
			dim = excluded.dim,
			vector = excluded.vector,
			updated_at = excluded.updated_at`,
		id, body.Model, len(values), vectors.Bytes(values), now)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"uid": uid, "model": body.Model, "dim": len(values)})
}

// indexSearch ranks stored vectors for this model. The query vector is not stored.
// One stored vector is in hand at a time. The scan does not load the library into memory.
func (s *Server) indexSearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method"})
		return
	}
	if s.Catalog == nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "catalog"})
		return
	}
	var body vectorBody
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "body"})
		return
	}
	if !vectors.ValidModel(body.Model) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "model"})
		return
	}
	query, err := vectors.Unpack(body.Dim, body.Vector)
	if err != nil || vectors.Normalize(query) != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "vector"})
		return
	}
	folder, err := vectors.CleanFolder(body.Folder)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "folder"})
		return
	}
	limit := vectors.Limit(body.Limit, vectors.DefaultLimit, vectors.MaxSearch)
	sqlText := `
		SELECT a.uid, v.dim, v.vector
		FROM asset_vectors v
		JOIN assets a ON a.id = v.asset_id
		WHERE v.model = ?
		  AND a.missing = 0
		  AND COALESCE(a.placement, 'active') != 'purged'`
	args := []any{body.Model}
	if folder != "" {
		sqlText += ` AND (a.rel_path = ? OR substr(a.rel_path, 1, ?) = ?)`
		args = append(args, folder, len(folder)+1, folder+"/")
	}
	rows, err := s.Catalog.Read.Query(sqlText, args...)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	defer rows.Close()
	best := make([]vectorMatch, 0, limit)
	for rows.Next() {
		var uid string
		var dim int
		var raw []byte
		if err := rows.Scan(&uid, &dim, &raw); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
			return
		}
		stored, ok := vectors.FromBlob(dim, raw)
		if !ok || len(stored) != len(query) {
			continue
		}
		best = keepMatch(best, limit, vectorMatch{UID: uid, Score: float64(vectors.Dot(query, stored))})
	}
	if err := rows.Err(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "catalog"})
		return
	}
	sort.Slice(best, func(i, j int) bool {
		if best[i].Score == best[j].Score {
			return best[i].UID < best[j].UID
		}
		return best[i].Score > best[j].Score
	})
	writeJSON(w, http.StatusOK, map[string]any{"model": body.Model, "matches": best})
}

func keepMatch(best []vectorMatch, limit int, item vectorMatch) []vectorMatch {
	if len(best) < limit {
		return append(best, item)
	}
	worst := 0
	for i := 1; i < len(best); i++ {
		if worseMatch(best[i], best[worst]) {
			worst = i
		}
	}
	if worseMatch(best[worst], item) {
		best[worst] = item
	}
	return best
}

func worseMatch(a, b vectorMatch) bool {
	if a.Score == b.Score {
		return a.UID > b.UID
	}
	return a.Score < b.Score
}

func queryLimit(raw string, max int) (int, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return vectors.DefaultLimit, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 0, strconv.ErrSyntax
	}
	return vectors.Limit(n, vectors.DefaultLimit, max), nil
}
