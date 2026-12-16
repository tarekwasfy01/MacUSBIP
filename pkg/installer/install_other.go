//go:build !darwin

package installer

import (
	"context"
	"fmt"
)

func installPackage(context.Context, string) error { return ErrUnsupportedPlatform }

func checkAppleTrust(context.Context, string) error {
	return fmt.Errorf("Apple signature checks require macOS: %w", ErrUnsupportedPlatform)
}
