package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/endless-net/msibuild"
)

func TestPackage(t *testing.T) {
	dir := t.TempDir()
	input, output := filepath.Join(dir, "package.xml"), filepath.Join(dir, "test.msi")
	if err := run([]string{"build", input, dir, output}, nil); err == nil {
		t.Fatal("missing input accepted")
	}
	if runtime.GOOS != "windows" {
		return
	}
	manifest := `<Installer><Package Name="Test" Manufacturer="EndlessNet" Version="0.2.1" Scope="perMachine" UpgradeCode="FF04C960-7DCB-4071-93AE-908A79D38F9D">
 <MajorUpgrade DowngradeErrorMessage="Newer version installed"/><MediaTemplate EmbedCab="yes"/>
 <StandardDirectory Id="ProgramFiles64Folder"><Directory Name="Example" Id="INSTALLDIR">
 <Component Id="App" Guid="*" Bitness="always64"><File Id="Exe" Source="app.exe" KeyPath="yes"><Shortcut Id="Menu" Directory="ProgramMenuFolder" Name="Example" Advertise="yes"/></File></Component>
 </Directory></StandardDirectory><StandardDirectory Id="ProgramMenuFolder"/>
 <Feature Id="Main" Level="1"><ComponentRef Id="App"/></Feature></Package></Installer>`
	if err := os.WriteFile(input, []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "app.exe"), []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := run([]string{"build", input, dir, output}, nil); err != nil {
		t.Fatal(err)
	}
	var result bytes.Buffer
	if err := run([]string{"inspect", output, dir}, &result); err != nil {
		t.Fatal(err)
	}
	var tables msibuild.Tables
	if err := json.Unmarshal(result.Bytes(), &tables); err != nil {
		t.Fatal(err)
	}
	if tables["Shortcut"][0]["Target"] != "Main" || tables["File"][0]["File"] != "Exe" {
		t.Fatal("wrong package")
	}
	cab, err := os.ReadFile(filepath.Join(dir, "payload.cab"))
	if err != nil || !bytes.HasPrefix(cab, []byte("MSCF")) {
		t.Fatalf("invalid CAB: %v", err)
	}
}
