package continuation

import (
	"encoding/base64"
	"encoding/json"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
)

const (
	version = 1
	overlap = int64(60_000_000)
)

type Feed string

const (
	OwnedCollections  Feed = "owned"
	SharedCollections Feed = "shared"
)

var sortKeyLen = map[Feed]int{
	OwnedCollections:  2,
	SharedCollections: 3,
}

type Continuation struct {
	V     int      `json:"v"`
	Feed  Feed     `json:"feed"`
	App   ente.App `json:"app"`
	Since *int64   `json:"since,omitempty"`
	High  *int64   `json:"high,omitempty"`
	Last  []int64  `json:"last,omitempty"`
}

// A token without High starts a session whose high-water mark is now.
func Decode(token string, feed Feed, app ente.App, now int64) (Continuation, error) {
	c := Continuation{V: version, Feed: feed, App: app}
	if token != "" {
		c = Continuation{}
		raw, err := base64.RawURLEncoding.DecodeString(token)
		if err != nil || json.Unmarshal(raw, &c) != nil {
			return Continuation{}, stacktrace.Propagate(ente.ErrBadRequest, "malformed continuation")
		}
	}
	if c.High == nil && c.Last == nil {
		c.High = &now
	}
	if c.V != version || c.Feed != feed || c.App != app || c.High == nil || *c.High > now ||
		(c.Since != nil && (*c.Since < 0 || *c.Since > *c.High)) ||
		(c.Last != nil && (len(c.Last) != sortKeyLen[feed] || c.Last[0] > *c.High)) {
		return Continuation{}, stacktrace.Propagate(ente.ErrBadRequest, "invalid continuation")
	}
	return c, nil
}

// A nil last starts the next session.
func (c Continuation) Next(last []int64) string {
	if last == nil {
		since := max(*c.High-overlap, 0)
		c = Continuation{V: version, Feed: c.Feed, App: c.App, Since: &since}
	} else {
		c.Last = last
	}
	raw, _ := json.Marshal(c)
	return base64.RawURLEncoding.EncodeToString(raw)
}
