package api

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sort"
	"strconv"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/collections"
	"github.com/ente/museum/pkg/repo"
	publicRepo "github.com/ente/museum/pkg/repo/public"
	"github.com/ente/museum/pkg/utils/continuation"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

const minute = int64(60_000_000)

type feedTest struct {
	t      *testing.T
	db     *sql.DB
	repo   *repo.CollectionRepository
	router *gin.Engine
	now    int64
}

type feedPage struct {
	Items        []json.RawMessage `json:"items"`
	HasMore      bool              `json:"hasMore"`
	Continuation string            `json:"continuation"`
}

type feedItem struct {
	ID           int64 `json:"id"`
	UpdationTime int64 `json:"updationTime"`
	Sharees      []struct {
		ID int64 `json:"id"`
	} `json:"sharees"`
	PublicURLs []json.RawMessage `json:"publicURLs"`
}

func newFeedTest(t *testing.T, userIDs ...int64) *feedTest {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	for _, userID := range userIDs {
		testutil.InsertUser(t, db, testutil.UserFixture{UserID: userID, Email: fmt.Sprintf("user%d@example.com", userID), CreationTime: 1})
	}
	collectionRepo := &repo.CollectionRepository{
		DB:                  db,
		CollectionLinkRepo:  publicRepo.NewCollectionLinkRepository(db, ""),
		SecretEncryptionKey: testutil.SecretEncryptionKey(),
		QueueRepo:           &repo.QueueRepository{DB: db},
	}
	h := &CollectionHandler{Controller: &collections.CollectionController{CollectionRepo: collectionRepo}}
	router := gin.New()
	router.GET("/collections/v2", h.GetV2)
	router.GET("/collections/v4/owned", h.GetOwnedV4)
	router.GET("/collections/v4/shared", h.GetSharedV4)
	now, err := collectionRepo.NowMicroseconds(t.Context())
	require.NoError(t, err)
	return &feedTest{t: t, db: db, repo: collectionRepo, router: router, now: now}
}

func (f *feedTest) collection(ownerID, updationTime int64) int64 {
	var collectionID int64
	err := f.db.QueryRow(`INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES($1, 'collection-key', 'nonce', 'album', 'album', '{}', $2, 'photos') RETURNING collection_id`, ownerID, updationTime).Scan(&collectionID)
	require.NoError(f.t, err)
	return collectionID
}

func (f *feedTest) share(collectionID, fromUserID, toUserID, updationTime int64) {
	_, err := f.db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, encrypted_key, updation_time, role_type, shared_at)
		VALUES($1, $2, $3, 'share-key', $4, 'VIEWER', $4)`, collectionID, fromUserID, toUserID, updationTime)
	require.NoError(f.t, err)
}

func (f *feedTest) collectionTime(collectionID int64) int64 {
	var updationTime int64
	require.NoError(f.t, f.db.QueryRow(`SELECT updation_time FROM collections WHERE collection_id = $1`, collectionID).Scan(&updationTime))
	return updationTime
}

func (f *feedTest) v2(userID int64) []json.RawMessage {
	response := f.request(userID, "/collections/v2", url.Values{"sinceTime": {"0"}}, "")
	require.Equal(f.t, http.StatusOK, response.Code, response.Body.String())
	var v2 struct {
		Collections []json.RawMessage `json:"collections"`
	}
	require.NoError(f.t, json.Unmarshal(response.Body.Bytes(), &v2))
	return v2.Collections
}

func (f *feedTest) request(userID int64, path string, query url.Values, app string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, path+"?"+query.Encode(), nil)
	req.Header.Set("X-Auth-User-ID", strconv.FormatInt(userID, 10))
	if app != "" {
		req.Header.Set("X-Client-Package", app)
	}
	response := httptest.NewRecorder()
	f.router.ServeHTTP(response, req)
	return response
}

func (f *feedTest) page(userID int64, feed string, token string, limit int) feedPage {
	response := f.request(userID, "/collections/v4/"+feed, url.Values{"continuation": {token}, "limit": {strconv.Itoa(limit)}}, "")
	require.Equal(f.t, http.StatusOK, response.Code, response.Body.String())
	var page feedPage
	require.NoError(f.t, json.Unmarshal(response.Body.Bytes(), &page))
	require.NotNil(f.t, page.Items)
	require.NotEmpty(f.t, page.Continuation)
	return page
}

func (f *feedTest) session(userID int64, feed string, token string, limit int) ([]json.RawMessage, string) {
	var items []json.RawMessage
	for {
		page := f.page(userID, feed, token, limit)
		require.LessOrEqual(f.t, len(page.Items), limit)
		items = append(items, page.Items...)
		token = page.Continuation
		if !page.HasMore {
			return items, token
		}
	}
}

func decodeItems(t *testing.T, raw []json.RawMessage) []feedItem {
	items := make([]feedItem, len(raw))
	for i, item := range raw {
		require.NoError(t, json.Unmarshal(item, &items[i]))
	}
	return items
}

func itemIDs(t *testing.T, raw []json.RawMessage) []int64 {
	ids := make([]int64, 0, len(raw))
	for _, item := range decodeItems(t, raw) {
		ids = append(ids, item.ID)
	}
	return ids
}

func decodeContinuation(t *testing.T, token string) continuation.Continuation {
	raw, err := base64.RawURLEncoding.DecodeString(token)
	require.NoError(t, err)
	var c continuation.Continuation
	require.NoError(t, json.Unmarshal(raw, &c))
	return c
}

func encodeContinuation(raw string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(raw))
}

func TestOwnedFeedPagesEqualTimestamps(t *testing.T) {
	f := newFeedTest(t, 1)
	key := f.now - 10*minute
	a, b, c := f.collection(1, key), f.collection(1, key), f.collection(1, key)

	first := f.page(1, "owned", "", 2)
	require.True(t, first.HasMore)
	require.Equal(t, []int64{a, b}, itemIDs(t, first.Items))
	second := f.page(1, "owned", first.Continuation, 2)
	require.False(t, second.HasMore)
	require.Equal(t, []int64{c}, itemIDs(t, second.Items))
}

func TestOwnedFeedKeepsFanOutInOneItem(t *testing.T) {
	f := newFeedTest(t, 1, 2, 3, 4)
	key := f.now - 10*minute
	first := f.collection(1, key)
	fanOut := f.collection(1, key)
	for _, shareeID := range []int64{2, 3, 4} {
		f.share(fanOut, 1, shareeID, key)
	}
	_, err := f.db.Exec(`INSERT INTO public_collection_tokens(collection_id, access_token, valid_till, device_limit, is_disabled)
		VALUES($1, 'disabled-link', 0, 0, TRUE), ($1, 'active-link', 0, 0, FALSE)`, fanOut)
	require.NoError(t, err)

	page := f.page(1, "owned", "", 1)
	require.True(t, page.HasMore)
	require.Equal(t, []int64{first}, itemIDs(t, page.Items))

	page = f.page(1, "owned", page.Continuation, 1)
	require.False(t, page.HasMore)
	items := decodeItems(t, page.Items)
	require.Len(t, items, 1)
	require.Equal(t, fanOut, items[0].ID)
	require.Len(t, items[0].Sharees, 3)
	require.Len(t, items[0].PublicURLs, 1)
}

func TestSharedFeedDeliversShareOnlyChangeOnce(t *testing.T) {
	f := newFeedTest(t, 1, 2)
	collectionID := f.collection(1, f.now-10*minute)
	shareTime := f.now - 5*minute
	f.share(collectionID, 1, 2, shareTime)

	items, next := f.session(2, "shared", "", 250)
	require.Len(t, items, 1)
	item := decodeItems(t, items)[0]
	require.Equal(t, collectionID, item.ID)
	require.Equal(t, shareTime, item.UpdationTime)

	items, _ = f.session(2, "shared", next, 250)
	require.Empty(t, items)
}

func TestUnshareTombstoneKeyIsMonotonic(t *testing.T) {
	f := newFeedTest(t, 1, 2)
	collectionID := f.collection(1, f.now-10*minute)
	f.share(collectionID, 1, 2, f.now-10*minute)
	oldKey := f.now + 60*minute
	_, err := f.db.Exec(`UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, oldKey, collectionID)
	require.NoError(t, err)

	status, err := f.repo.UnShareContext(t.Context(), collectionID, 2)
	require.NoError(t, err)
	require.Equal(t, ente.CollectionUnshared, status)
	var tombstoneKey int64
	require.NoError(t, f.db.QueryRow(`SELECT updation_time FROM collection_shares WHERE collection_id = $1 AND to_user_id = $2`, collectionID, 2).Scan(&tombstoneKey))
	require.Greater(t, tombstoneKey, oldKey)

	high := oldKey + minute
	page := continuation.Continuation{High: &high, Last: []int64{oldKey, collectionID, 1}}
	changes, last, err := f.repo.GetSharedCollectionsPage(t.Context(), 2, ente.Photos, page, 250)
	require.NoError(t, err)
	require.Nil(t, last)
	require.Len(t, changes, 1)
	require.True(t, changes[0].IsDeleted)
	require.Equal(t, tombstoneKey, changes[0].UpdationTime)
}

func TestOwnedFeedNextSessionDeliversLateCommit(t *testing.T) {
	f := newFeedTest(t, 1)
	f.collection(1, f.now-10*minute)
	items, next := f.session(1, "owned", "", 250)
	require.Len(t, items, 1)

	high := *decodeContinuation(t, next).Since + minute
	late := f.collection(1, high-1)
	items, _ = f.session(1, "owned", next, 250)
	require.Equal(t, []int64{late}, itemIDs(t, items))
}

func TestCollectionFeedsReturnEmptyPages(t *testing.T) {
	f := newFeedTest(t, 1)
	for _, feed := range []string{"owned", "shared"} {
		token := ""
		for range 2 {
			response := f.request(1, "/collections/v4/"+feed, url.Values{"continuation": {token}}, "")
			require.Equal(t, http.StatusOK, response.Code, response.Body.String())
			var page feedPage
			require.NoError(t, json.Unmarshal(response.Body.Bytes(), &page))
			require.Contains(t, response.Body.String(), `"items":[]`)
			require.False(t, page.HasMore)
			require.NotEmpty(t, page.Continuation)
			token = page.Continuation
		}
	}
}

func TestCollectionFeedRepeatsPage(t *testing.T) {
	f := newFeedTest(t, 1)
	for range 3 {
		f.collection(1, f.now-10*minute)
	}
	first := f.page(1, "owned", "", 2)
	query := url.Values{"continuation": {first.Continuation}, "limit": {"2"}}
	once := f.request(1, "/collections/v4/owned", query, "")
	twice := f.request(1, "/collections/v4/owned", query, "")
	require.Equal(t, http.StatusOK, once.Code)
	require.Equal(t, once.Body.String(), twice.Body.String())
}

func TestCollectionFeedsRejectBadContinuations(t *testing.T) {
	f := newFeedTest(t, 1)
	f.collection(1, f.now-10*minute)
	owned := f.page(1, "owned", "", 250).Continuation
	high := f.now - minute
	for name, tc := range map[string]struct {
		feed, token, app string
	}{
		"wrong feed":    {"shared", owned, ""},
		"wrong app":     {"owned", owned, "io.ente.locker"},
		"wrong version": {"owned", encodeContinuation(`{"v":2,"feed":"owned","app":"photos"}`), ""},
		"key > high":    {"owned", encodeContinuation(fmt.Sprintf(`{"v":1,"feed":"owned","app":"photos","high":%d,"last":[%d,1]}`, high, high+1)), ""},
		"high > now":    {"owned", encodeContinuation(fmt.Sprintf(`{"v":1,"feed":"owned","app":"photos","high":%d}`, f.now+60*minute)), ""},
		"since > high":  {"owned", encodeContinuation(fmt.Sprintf(`{"v":1,"feed":"owned","app":"photos","since":%d,"high":%d}`, high+1, high)), ""},
		"since < 0":     {"owned", encodeContinuation(`{"v":1,"feed":"owned","app":"photos","since":-1}`), ""},
		"last arity":    {"shared", encodeContinuation(fmt.Sprintf(`{"v":1,"feed":"shared","app":"photos","high":%d,"last":[%d,1]}`, high, high)), ""},
		"garbage":       {"owned", "not a continuation", ""},
		"bad json":      {"owned", encodeContinuation(`{"v":1,`), ""},
	} {
		response := f.request(1, "/collections/v4/"+tc.feed, url.Values{"continuation": {tc.token}}, tc.app)
		require.Equal(t, http.StatusBadRequest, response.Code, name)
	}
}

func TestCollectionFeedsMatchV2(t *testing.T) {
	f := newFeedTest(t, 1, 2, 3)
	key := f.now - 10*minute
	shared := f.collection(1, key)
	f.share(shared, 1, 2, key+1)
	f.share(shared, 1, 3, key+2)
	deleted := f.collection(1, key+3)
	_, err := f.db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, deleted)
	require.NoError(t, err)
	f.collection(1, key+4)
	incoming := f.collection(2, key+5)
	f.share(incoming, 2, 1, key+6)
	f.share(incoming, 2, 3, key+7)
	unshared := f.collection(2, key+8)
	f.share(unshared, 2, 1, key+9)
	_, err = f.db.Exec(`UPDATE collection_shares SET is_deleted = TRUE WHERE collection_id = $1`, unshared)
	require.NoError(t, err)
	_, err = f.db.Exec(`INSERT INTO public_collection_tokens(collection_id, access_token, valid_till, device_limit, pw_hash, pw_nonce, mem_limit, ops_limit, enable_download, min_role)
		VALUES($1, 'owned-link', 7, 3, 'hash', 'nonce', 64, 2, FALSE, 'COLLABORATOR'), ($2, 'viewer-link', 0, 0, NULL, NULL, NULL, NULL, TRUE, NULL)`, shared, incoming)
	require.NoError(t, err)

	v2 := f.v2(1)
	owned, _ := f.session(1, "owned", "", 1)
	sharedWith, _ := f.session(1, "shared", "", 1)

	want := normalizedByID(t, v2)
	got := normalizedByID(t, append(owned, sharedWith...))
	require.Len(t, want, 5)
	require.Equal(t, len(owned)+len(sharedWith), len(got))
	require.Equal(t, want, got)
}

func normalizedByID(t *testing.T, items []json.RawMessage) map[int64]string {
	result := make(map[int64]string, len(items))
	for _, raw := range items {
		var item map[string]any
		require.NoError(t, json.Unmarshal(raw, &item))
		if sharees, ok := item["sharees"].([]any); ok {
			sort.Slice(sharees, func(i, j int) bool {
				return sharees[i].(map[string]any)["id"].(float64) < sharees[j].(map[string]any)["id"].(float64)
			})
		}
		normalized, err := json.Marshal(item)
		require.NoError(t, err)
		result[int64(item["id"].(float64))] = string(normalized)
	}
	return result
}

func TestCollectionWritesIncrementFutureUpdationTime(t *testing.T) {
	f := newFeedTest(t, 1)
	future := f.now + 60*minute
	collectionID := f.collection(1, future)

	require.NoError(t, f.repo.Rename(collectionID, "encrypted-name", "name-nonce"))
	require.Equal(t, future+1, f.collectionTime(collectionID))
	_, err := f.repo.UpdateMagicMetadata(t.Context(), collectionID, ente.MagicMetadata{Data: "data", Header: "header"}, false)
	require.NoError(t, err)
	require.Equal(t, future+2, f.collectionTime(collectionID))
	_, err = f.repo.UpdateMagicMetadata(t.Context(), collectionID, ente.MagicMetadata{Data: "data", Header: "header"}, true)
	require.NoError(t, err)
	require.Equal(t, future+3, f.collectionTime(collectionID))
}

func TestCollectionLinkWritesIncrementFutureUpdationTime(t *testing.T) {
	f := newFeedTest(t, 1)
	future := f.now + 60*minute
	collectionID := f.collection(1, future)
	links := f.repo.CollectionLinkRepo

	require.NoError(t, links.Insert(t.Context(), collectionID, "link-token", 0, 0, false, false, nil))
	require.Equal(t, future+1, f.collectionTime(collectionID))
	link, err := links.GetActiveCollectionLinkRow(t.Context(), collectionID)
	require.NoError(t, err)
	link.DeviceLimit = 5
	require.NoError(t, links.UpdatePublicCollectionToken(t.Context(), link))
	require.Equal(t, future+2, f.collectionTime(collectionID))
}

func TestOwnedFeedMatchesV2ForNullShareRole(t *testing.T) {
	f := newFeedTest(t, 1, 2)
	collectionID := f.collection(1, f.now-10*minute)
	f.share(collectionID, 1, 2, f.now-10*minute)
	_, err := f.db.Exec(`UPDATE collection_shares SET role_type = NULL WHERE collection_id = $1`, collectionID)
	require.NoError(t, err)

	page := f.page(1, "owned", "", 250)
	want := normalizedByID(t, f.v2(1))
	require.Equal(t, want, normalizedByID(t, page.Items))
	require.Contains(t, want[collectionID], `"role":"UNKNOWN"`)
}

func TestUnshareRaceDeliversNewerTombstone(t *testing.T) {
	testTombstoneAfterConcurrentCollectionWrite(t, func(f *feedTest, collectionID int64) error {
		_, err := f.repo.UnShareContext(context.Background(), collectionID, 2)
		return err
	})
}

func TestScheduleDeleteRaceDeliversNewerTombstone(t *testing.T) {
	testTombstoneAfterConcurrentCollectionWrite(t, func(f *feedTest, collectionID int64) error {
		return f.repo.ScheduleDelete(collectionID)
	})
}

func testTombstoneAfterConcurrentCollectionWrite(t *testing.T, revoke func(*feedTest, int64) error) {
	f := newFeedTest(t, 1, 2)
	collectionID := f.collection(1, f.now-10*minute)
	f.share(collectionID, 1, 2, f.now-10*minute)
	future := f.now + 60*minute

	writer, err := f.db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	defer writer.Rollback()
	_, err = writer.Exec(`UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, future, collectionID)
	require.NoError(t, err)
	revoked := make(chan error, 1)
	go func() { revoked <- revoke(f, collectionID) }()
	f.waitForLock()
	require.NoError(t, writer.Commit())
	require.NoError(t, <-revoked)
	require.Equal(t, future+1, f.collectionTime(collectionID))

	high := future + minute
	page := continuation.Continuation{High: &high, Last: []int64{future, collectionID, 1}}
	changes, _, err := f.repo.GetSharedCollectionsPage(t.Context(), 2, ente.Photos, page, 250)
	require.NoError(t, err)
	require.Len(t, changes, 1)
	require.True(t, changes[0].IsDeleted)
	require.Greater(t, changes[0].UpdationTime, future+1)
}

func TestUnshareLocksSenderRowsInOrderBeforeCollection(t *testing.T) {
	f := newFeedTest(t, 1, 2, 3)
	collectionID := f.collection(1, f.now-10*minute)
	f.share(collectionID, 3, 2, f.now-10*minute)
	f.share(collectionID, 1, 2, f.now-10*minute)

	writer, err := f.db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	defer writer.Rollback()
	_, err = writer.Exec(`UPDATE collection_shares SET updation_time = updation_time + 1
		WHERE collection_id = $1 AND from_user_id = 1 AND to_user_id = 2`, collectionID)
	require.NoError(t, err)
	type result struct {
		status ente.CollectionShareStatus
		err    error
	}
	unshared := make(chan result, 1)
	go func() {
		status, err := f.repo.UnShareContext(context.Background(), collectionID, 2)
		unshared <- result{status, err}
	}()
	f.waitForLock()
	_, err = writer.Exec(`SELECT 1 FROM collection_shares
		WHERE collection_id = $1 AND from_user_id = 3 AND to_user_id = 2 FOR UPDATE NOWAIT`, collectionID)
	require.NoError(t, err)
	_, err = writer.Exec(`UPDATE collections SET updation_time = updation_time + 1 WHERE collection_id = $1`, collectionID)
	require.NoError(t, err)
	require.NoError(t, writer.Commit())

	got := <-unshared
	require.NoError(t, got.err)
	require.Equal(t, ente.CollectionUnshared, got.status)
	var active int
	require.NoError(t, f.db.QueryRow(`SELECT count(*) FROM collection_shares WHERE collection_id = $1 AND NOT is_deleted`, collectionID).Scan(&active))
	require.Zero(t, active)
}

func (f *feedTest) waitForLock() {
	deadline := time.Now().Add(10 * time.Second)
	for {
		var waiting int
		require.NoError(f.t, f.db.QueryRow(`SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'`).Scan(&waiting))
		if waiting > 0 {
			return
		}
		require.True(f.t, time.Now().Before(deadline), "the write never waited on a row lock")
		time.Sleep(10 * time.Millisecond)
	}
}
