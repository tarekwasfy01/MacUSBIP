//go:build darwin

package installer

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

func installPackage(ctx context.Context, packagePath string) error {
	args := []string{"-pkg", packagePath, "-target", "/"}
	if os.Geteuid() == 0 {
		return runInstaller(ctx, "/usr/sbin/installer", args...)
	}
	shellCommand := "/usr/sbin/installer -pkg " + shellQuote(packagePath) + " -target /"
	script := "do shell script " + strconv.Quote(shellCommand) + " with administrator privileges"
	return runInstaller(ctx, "/usr/bin/osascript", "-e", script)
}

func checkAppleTrust(ctx context.Context, packagePath string) error {
	if err := runInstaller(ctx, "/usr/sbin/pkgutil", "--check-signature", packagePath); err != nil {
		return fmt.Errorf("Apple package signature check: %w", err)
	}
	if err := runInstaller(ctx, "/usr/bin/xcrun", "stapler", "validate", packagePath); err != nil {
		return fmt.Errorf("Apple notarization ticket check: %w", err)
	}
	return nil
}

func runInstaller(ctx context.Context, executable string, args ...string) error {
	cmd := exec.CommandContext(ctx, executable, args...)
	output, err := cmd.CombinedOutput()
	if err != nil {
		message := strings.TrimSpace(string(output))
		if message != "" {
			return fmt.Errorf("%s: %w: %s", executable, err, message)
		}
		return fmt.Errorf("%s: %w", executable, err)
	}
	return nil
}

func shellQuote(value string) string {
	return "'" + strings.ReplaceAll(value, "'", "'\\''") + "'"
}
