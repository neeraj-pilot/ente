package collections

import (
	"context"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/continuation"
	"github.com/ente/stacktrace"
)

func (c *CollectionController) GetOwnedV2(userID int64, sinceTime int64, app ente.App) ([]ente.Collection, error) {
	collections, err := c.CollectionRepo.GetCollectionsOwnedByUserV2(userID, sinceTime, app)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return collections, nil
}

func (c *CollectionController) GetSharedWith(userID int64, sinceTime int64, app ente.App) ([]ente.Collection, error) {
	collections, err := c.CollectionRepo.GetCollectionsSharedWithUser(userID, sinceTime, app)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return collections, nil
}

func (c *CollectionController) GetOwnedV4(ctx context.Context, userID int64, app ente.App, token string, limit int) ([]ente.Collection, bool, string, error) {
	page, err := c.decodeFeedPage(ctx, token, continuation.OwnedCollections, app)
	if err != nil {
		return nil, false, "", stacktrace.Propagate(err, "")
	}
	collections, last, err := c.CollectionRepo.GetOwnedCollectionsPage(ctx, userID, app, page, limit)
	if err != nil {
		return nil, false, "", stacktrace.Propagate(err, "")
	}
	return collections, last != nil, page.Next(last), nil
}

func (c *CollectionController) GetSharedV4(ctx context.Context, userID int64, app ente.App, token string, limit int) ([]ente.Collection, bool, string, error) {
	page, err := c.decodeFeedPage(ctx, token, continuation.SharedCollections, app)
	if err != nil {
		return nil, false, "", stacktrace.Propagate(err, "")
	}
	collections, last, err := c.CollectionRepo.GetSharedCollectionsPage(ctx, userID, app, page, limit)
	if err != nil {
		return nil, false, "", stacktrace.Propagate(err, "")
	}
	return collections, last != nil, page.Next(last), nil
}

func (c *CollectionController) decodeFeedPage(ctx context.Context, token string, feed continuation.Feed, app ente.App) (continuation.Continuation, error) {
	now, err := c.CollectionRepo.NowMicroseconds(ctx)
	if err != nil {
		return continuation.Continuation{}, stacktrace.Propagate(err, "")
	}
	return continuation.Decode(token, feed, app, now)
}
