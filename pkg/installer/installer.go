// Package installer embeds the untouched, signed MacUSBIP release installer.
// It verifies the embedded archive and PKG bytes before extraction or install.
package installer

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const (
	// Version is the MacUSBIP release version contained in this package.
	Version = "0.1.58"

	// PackageSHA256 is the SHA-256 digest of the original release PKG.
	PackageSHA256 = "8e385bbdcaac65d98fe84c6edc20785a89d20860ab6d4564cc24743db531fcc7"

	archiveSHA256 = "2659553b6df2324b89447fc2c7e67809e1dd7d376628b55ed06b040a3a17b8d8"
	packageName   = "MacUSBIP-0.1.58.pkg"
)

// ErrUnsupportedPlatform means the macOS Installer cannot run on this OS.
var ErrUnsupportedPlatform = errors.New("MacUSBIP PKG installation requires macOS")

//go:embed data/MacUSBIP-0.1.58.pkg.zip
var embedded embed.FS

// Info describes the verified release embedded in the Go module.
type Info struct {
	Version       string
	PackageName   string
	PackageSHA256 string
	ArchiveSHA256 string
}

func verifiedPackage() ([]byte, []byte, error) {
	archive, err := embedded.ReadFile("data/MacUSBIP-0.1.58.pkg.zip")
	if err != nil {
		return nil, nil, fmt.Errorf("read embedded PKG archive: %w", err)
	}
	archiveHash := sha256.Sum256(archive)
	if hex.EncodeToString(archiveHash[:]) != archiveSHA256 {
		return nil, nil, fmt.Errorf("embedded PKG ZIP checksum mismatch")
	}
	zr, err := zip.NewReader(bytes.NewReader(archive), int64(len(archive)))
	if err != nil {
		return nil, nil, fmt.Errorf("open embedded PKG ZIP: %w", err)
	}
	var selected *zip.File
	for _, item := range zr.File {
		if item.FileInfo().IsDir() {
			continue
		}
		if selected != nil || item.Name != packageName {
			return nil, nil, fmt.Errorf("unexpected file in embedded PKG ZIP: %q", item.Name)
		}
		selected = item
	}
	if selected == nil {
		return nil, nil, fmt.Errorf("PKG missing from embedded ZIP")
	}
	reader, err := selected.Open()
	if err != nil {
		return nil, nil, fmt.Errorf("open embedded PKG: %w", err)
	}
	pkg, readErr := io.ReadAll(reader)
	closeErr := reader.Close()
	if readErr != nil {
		return nil, nil, fmt.Errorf("read embedded PKG: %w", readErr)
	}
	if closeErr != nil {
		return nil, nil, fmt.Errorf("close embedded PKG: %w", closeErr)
	}
	pkgHash := sha256.Sum256(pkg)
	if hex.EncodeToString(pkgHash[:]) != PackageSHA256 {
		return nil, nil, fmt.Errorf("embedded PKG checksum mismatch")
	}
	return archive, pkg, nil
}

// Verify checks that the ZIP layout and the extracted PKG bytes match the
// pinned MacUSBIP release checksums. It does not replace Apple's certificate
// and notarization checks performed by Installer.
func Verify() (Info, error) {
	_, _, err := verifiedPackage()
	if err != nil {
		return Info{}, err
	}
	return Info{
		Version: Version, PackageName: packageName,
		PackageSHA256: PackageSHA256, ArchiveSHA256: archiveSHA256,
	}, nil
}

// Extract writes a verified, byte-identical PKG into destination. The caller
// owns the returned temporary file and should remove it when finished.
func Extract(destination string) (string, error) {
	if strings.TrimSpace(destination) == "" {
		return "", fmt.Errorf("destination directory is empty")
	}
	_, pkg, err := verifiedPackage()
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(destination, 0o700); err != nil {
		return "", fmt.Errorf("create extraction directory: %w", err)
	}
	file, err := os.CreateTemp(destination, "MacUSBIP-"+Version+"-*.pkg")
	if err != nil {
		return "", fmt.Errorf("create temporary PKG: %w", err)
	}
	path := filepath.Clean(file.Name())
	if err := file.Chmod(0o600); err != nil {
		file.Close()
		os.Remove(path)
		return "", fmt.Errorf("secure temporary PKG: %w", err)
	}
	if _, err := file.Write(pkg); err != nil {
		file.Close()
		os.Remove(path)
		return "", fmt.Errorf("write temporary PKG: %w", err)
	}
	if err := file.Sync(); err != nil {
		file.Close()
		os.Remove(path)
		return "", fmt.Errorf("sync temporary PKG: %w", err)
	}
	if err := file.Close(); err != nil {
		os.Remove(path)
		return "", fmt.Errorf("close temporary PKG: %w", err)
	}
	return path, nil
}

// Install extracts the verified PKG to a temporary directory and invokes the
// native Installer. On macOS it uses the standard administrator authorization
// dialog when the current process is not already root.
func Install(ctx context.Context) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	tempDir, err := os.MkdirTemp("", "macusbip-install-")
	if err != nil {
		return fmt.Errorf("create installation temporary directory: %w", err)
	}
	defer os.RemoveAll(tempDir)
	pkgPath, err := Extract(tempDir)
	if err != nil {
		return err
	}
	return installPackage(ctx, pkgPath)
}

// CheckAppleTrust asks Apple's command-line tools to check the PKG signature
// and stapled ticket. Installer still performs its own checks during Install.
func CheckAppleTrust(ctx context.Context, packagePath string) error {
	return checkAppleTrust(ctx, packagePath)
}
