package httpapi

import (
	"encoding/json"
	"net/http"
	"path/filepath"
	"strings"
	"testing"

	"zimage/helper/internal/db"
	"zimage/helper/internal/vectors"
)

func TestVectorIndexStoresAndRanksOnMainAndMirror(t *testing.T) {
	root := t.TempDir()
	catalog, err := db.Open(filepath.Join(root, ".zimage", "catalog", "catalog.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer catalog.Close()
	insertAPIAsset(t, catalog, "near", "Photos/2024/near.jpg", 0.9, "2024-06-01")
	insertAPIAsset(t, catalog, "far", "Photos/2024/far.jpg", 0.9, "2024-05-01")
	insertAPIAsset(t, catalog, "other", "Photos/2020/other.jpg", 0.9, "2020-01-01")
	insertAPIAsset(t, catalog, "raw", "Photos/2024/raw.nef", 0.9, "2024-07-01")
	insertAPIAsset(t, catalog, "clip", "Photos/2024/clip.mp4", 0.9, "2024-07-02")
	insertAPIAsset(t, catalog, "plain", "Photos/2024/plain.jpg", 0.9, "2024-07-03")
	for _, uid := range []string{"near", "far", "other", "raw"} {
		if _, err := catalog.Write.Exec(`UPDATE assets SET thumb_rel = ? WHERE uid = ?`, ".zimage/cache/thumbs/"+uid+".jpg", uid); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := catalog.Write.Exec(`UPDATE assets SET media_class = 'raw' WHERE uid = 'raw'`); err != nil {
		t.Fatal(err)
	}
	if _, err := catalog.Write.Exec(`UPDATE assets SET media_class = 'video', thumb_rel = '.zimage/cache/thumbs/clip.jpg' WHERE uid = 'clip'`); err != nil {
		t.Fatal(err)
	}

	pair, leaf, err := GenerateCert()
	if err != nil {
		t.Fatal(err)
	}
	server := NewServer(root, true, true, "token-value", catalog, pair, leaf)
	client, base := startServer(t, server)

	pending := authorizedGet(t, client, base+"/v1/index/pending?model=clip-512&folder="+urlQuery("Photos/2024"))
	body := readAll(t, pending)
	if pending.StatusCode != http.StatusOK {
		t.Fatalf("pending %d %s", pending.StatusCode, body)
	}
	var page struct {
		UIDs []string `json:"uids"`
	}
	if err := json.Unmarshal([]byte(body), &page); err != nil {
		t.Fatal(err)
	}
	if stringsJoin(page.UIDs) != "raw,near,far" {
		t.Fatalf("pending %v", page.UIDs)
	}

	axis := func(x, y float32) string {
		values := []float32{x, y}
		if err := vectors.Normalize(values); err != nil {
			t.Fatal(err)
		}
		return vectors.Pack(values)
	}
	put := func(uid, vector string) {
		t.Helper()
		raw, err := json.Marshal(map[string]any{"model": "clip-512", "dim": 2, "vector": vector})
		if err != nil {
			t.Fatal(err)
		}
		resp := authorizedSend(t, client, http.MethodPut, base+"/v1/assets/"+uid+"/vector", raw)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("put %s %d %s", uid, resp.StatusCode, readAll(t, resp))
		}
		readAll(t, resp)
	}
	put("near", axis(1, 0))
	put("far", axis(0, 1))

	again := authorizedGet(t, client, base+"/v1/index/pending?model=clip-512&folder="+urlQuery("Photos/2024"))
	againBody := readAll(t, again)
	page = struct {
		UIDs []string `json:"uids"`
	}{}
	if err := json.Unmarshal([]byte(againBody), &page); err != nil {
		t.Fatal(err)
	}
	if stringsJoin(page.UIDs) != "raw" {
		t.Fatalf("pending after put %v", page.UIDs)
	}

	searchRaw, err := json.Marshal(map[string]any{
		"model": "clip-512", "dim": 2, "vector": axis(4, 0), "folder": "Photos/2024", "limit": 5,
	})
	if err != nil {
		t.Fatal(err)
	}
	found := authorizedSend(t, client, http.MethodPost, base+"/v1/index/search", searchRaw)
	foundBody := readAll(t, found)
	if found.StatusCode != http.StatusOK {
		t.Fatalf("search %d %s", found.StatusCode, foundBody)
	}
	var decoded struct {
		Matches []vectorMatch `json:"matches"`
	}
	if err := json.Unmarshal([]byte(foundBody), &decoded); err != nil {
		t.Fatal(err)
	}
	if len(decoded.Matches) != 2 || decoded.Matches[0].UID != "near" || decoded.Matches[0].Score < 0.99 || decoded.Matches[1].UID != "far" {
		t.Fatalf("matches %+v", decoded.Matches)
	}

	server.Close()
	mirror := NewServer(root, true, true, "token-value", catalog, pair, leaf)
	mirror.Mirror = true
	mirrorClient, mirrorBase := startServer(t, mirror)
	mirrorPut, err := json.Marshal(map[string]any{"model": "clip-512", "dim": 2, "vector": axis(1, 1)})
	if err != nil {
		t.Fatal(err)
	}
	stored := authorizedSend(t, mirrorClient, http.MethodPut, mirrorBase+"/v1/assets/raw/vector", mirrorPut)
	if stored.StatusCode != http.StatusOK {
		t.Fatalf("mirror put %d %s", stored.StatusCode, readAll(t, stored))
	}
	readAll(t, stored)
	refused := authorizedSend(t, mirrorClient, http.MethodPost, mirrorBase+"/v1/files/rename", []byte(`{"from":"Photos/2024/raw.nef","to":"Photos/2024/nope.nef"}`))
	if refused.StatusCode != http.StatusForbidden {
		t.Fatalf("mirror rename %d %s", refused.StatusCode, readAll(t, refused))
	}
	readAll(t, refused)
}

func stringsJoin(ids []string) string {
	return strings.Join(ids, ",")
}
