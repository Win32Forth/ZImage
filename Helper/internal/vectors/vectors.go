// Package vectors stores one unit-length float32 vector per asset and model.
// The bytes are little-endian. Search is a dot product, so both sides are normalized on the way in.
package vectors

import (
	"encoding/base64"
	"encoding/binary"
	"errors"
	"math"
	"path"
	"strings"
)

const (
	// MaxDim is the longest vector this helper will store.
	// The macOS image taxonomy is about 1,300 labels and still fits.
	MaxDim = 2048
	// DefaultLimit is the page size when the caller omits limit.
	DefaultLimit = 50
	// MaxPending is the most asset ids one indexing page returns.
	MaxPending = 100
	// MaxSearch is the most matches one search returns.
	MaxSearch = 200
)

var (
	ErrModel  = errors.New("model")
	ErrVector = errors.New("vector")
	ErrFolder = errors.New("folder")
)

// ValidModel accepts the short name stored with the vector. The name is the model id, not a sentence.
func ValidModel(name string) bool {
	if name == "" || len(name) > 64 {
		return false
	}
	for _, r := range name {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '.', r == '_', r == '-':
		default:
			return false
		}
	}
	return true
}

// CleanFolder accepts an empty folder, which means the whole library, or one relative directory.
func CleanFolder(folder string) (string, error) {
	folder = strings.TrimSpace(folder)
	if folder == "" {
		return "", nil
	}
	if strings.Contains(folder, "..") || strings.Contains(folder, `\`) || strings.HasPrefix(folder, "/") {
		return "", ErrFolder
	}
	folder = path.Clean(folder)
	if folder == "." || strings.Contains(folder, "..") {
		return "", ErrFolder
	}
	return folder, nil
}

// Limit clamps a requested page size. Zero selects the default.
func Limit(requested, fallback, max int) int {
	if requested <= 0 {
		return fallback
	}
	if requested > max {
		return max
	}
	return requested
}

// Unpack decodes a standard-base64 little-endian float32 vector of dim numbers.
func Unpack(dim int, encoded string) ([]float32, error) {
	if dim < 1 || dim > MaxDim {
		return nil, ErrVector
	}
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(raw) != dim*4 {
		return nil, ErrVector
	}
	out := make([]float32, dim)
	for i := range out {
		v := math.Float32frombits(binary.LittleEndian.Uint32(raw[i*4:]))
		if math.IsNaN(float64(v)) || math.IsInf(float64(v), 0) {
			return nil, ErrVector
		}
		out[i] = v
	}
	return out, nil
}

// Bytes encodes a vector as little-endian float32. The caller normalizes first.
func Bytes(values []float32) []byte {
	raw := make([]byte, len(values)*4)
	for i, v := range values {
		binary.LittleEndian.PutUint32(raw[i*4:], math.Float32bits(v))
	}
	return raw
}

// Pack encodes a normalized vector as standard base64. The caller normalizes first.
func Pack(values []float32) string {
	return base64.StdEncoding.EncodeToString(Bytes(values))
}

// Normalize scales values to length 1. A zero vector is refused.
func Normalize(values []float32) error {
	var sum float64
	for _, v := range values {
		sum += float64(v) * float64(v)
	}
	if sum == 0 || math.IsNaN(sum) || math.IsInf(sum, 0) {
		return ErrVector
	}
	inv := 1 / math.Sqrt(sum)
	for i := range values {
		values[i] = float32(float64(values[i]) * inv)
	}
	return nil
}

// Dot is the cosine score of two equal-length unit vectors.
func Dot(a, b []float32) float32 {
	if len(a) != len(b) {
		return 0
	}
	var sum float64
	for i := range a {
		sum += float64(a[i]) * float64(b[i])
	}
	return float32(sum)
}

// FromBlob reads a stored vector. A length that is not dim float32s is skipped by the caller.
func FromBlob(dim int, raw []byte) ([]float32, bool) {
	if dim < 1 || len(raw) != dim*4 {
		return nil, false
	}
	out := make([]float32, dim)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(raw[i*4:]))
	}
	return out, true
}
