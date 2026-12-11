// Package topic builds and parses <scope>/<group>/<channel> topics.
// Ported from BeeSolve realtime-core.
package topic

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
)

const (
	// MaxTopicBytes is the exclusive upper bound on a full topic length.
	MaxTopicBytes = 256
	// MaxLevels is the maximum number of levels in a full topic.
	MaxLevels = 8
)

var (
	idPattern      = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
	channelPattern = regexp.MustCompile(`^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+){0,5}$`)

	ErrInvalidID      = errors.New("invalid id, expected [A-Za-z0-9_-]{1,128}")
	ErrInvalidChannel = errors.New("invalid channel, expected 1-6 levels of [A-Za-z0-9_-]")
	ErrTooLong        = errors.New("topic is 256 bytes or longer")
	ErrTooDeep        = errors.New("topic has more than 8 levels")
	ErrMalformed      = errors.New("malformed topic")
)

// IsSafeID reports whether v matches [A-Za-z0-9_-]{1,128}.
func IsSafeID(v string) bool { return idPattern.MatchString(v) }

// IsChannel reports whether v is 1-6 levels of safe segments.
func IsChannel(v string) bool { return channelPattern.MatchString(v) }

// Build returns <scope>/<group>/<channel>.
func Build(scope, group, channel string) (string, error) {
	if !IsSafeID(scope) {
		return "", fmt.Errorf("scope %q: %w", scope, ErrInvalidID)
	}
	if !IsSafeID(group) {
		return "", fmt.Errorf("group %q: %w", group, ErrInvalidID)
	}
	if !IsChannel(channel) {
		return "", fmt.Errorf("channel %q: %w", channel, ErrInvalidChannel)
	}
	t := scope + "/" + group + "/" + channel
	if len(t) >= MaxTopicBytes {
		return "", ErrTooLong
	}
	if strings.Count(t, "/")+1 > MaxLevels {
		return "", ErrTooDeep
	}
	return t, nil
}

// Parse splits a topic of the given scope into group and channel.
func Parse(scope, topic string) (group, channel string, err error) {
	if !IsSafeID(scope) {
		return "", "", fmt.Errorf("scope %q: %w", scope, ErrInvalidID)
	}
	rest, ok := strings.CutPrefix(topic, scope+"/")
	if !ok {
		return "", "", ErrMalformed
	}
	group, channel, ok = strings.Cut(rest, "/")
	if !ok || !IsSafeID(group) || !IsChannel(channel) {
		return "", "", ErrMalformed
	}
	if len(topic) >= MaxTopicBytes {
		return "", "", ErrTooLong
	}
	return group, channel, nil
}

// SessionChannel returns "<sessionID>/<name>", the channel for one session stream.
func SessionChannel(sessionID, name string) (string, error) {
	if !IsSafeID(sessionID) || !IsSafeID(name) {
		return "", ErrInvalidID
	}
	return sessionID + "/" + name, nil
}
