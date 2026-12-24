package vectors

import (
	"math"
	"testing"
)

func TestNormalizePackAndDot(t *testing.T) {
	values := []float32{3, 0}
	if err := Normalize(values); err != nil {
		t.Fatal(err)
	}
	if math.Abs(float64(values[0]-1)) > 1e-6 || values[1] != 0 {
		t.Fatalf("normalized %v", values)
	}
	if err := Normalize([]float32{0, 0}); err == nil {
		t.Fatal("zero vector was accepted")
	}
	packed := Pack(values)
	back, err := Unpack(2, packed)
	if err != nil {
		t.Fatal(err)
	}
	if Dot(values, back) < 0.999 {
		t.Fatalf("dot %v", Dot(values, back))
	}
	if _, err := Unpack(2, packed[:4]); err == nil {
		t.Fatal("short vector was accepted")
	}
	if ValidModel("") || ValidModel("a b") || !ValidModel("clip-512") {
		t.Fatal("model name")
	}
	if folder, err := CleanFolder(" Photos/2024 "); err != nil || folder != "Photos/2024" {
		t.Fatalf("folder %q %v", folder, err)
	}
	if _, err := CleanFolder("Photos/../secret"); err == nil {
		t.Fatal("parent folder was accepted")
	}
	if Limit(0, DefaultLimit, MaxPending) != DefaultLimit || Limit(1000, DefaultLimit, MaxPending) != MaxPending {
		t.Fatal("limit")
	}
}
