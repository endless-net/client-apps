// Command installer connects the application packaging scripts to msibuild.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/endless-net/msibuild"
)

func run(args []string, out io.Writer) error {
	switch {
	case len(args) == 4 && args[0] == "build":
		manifest, err := os.ReadFile(args[1])
		if err != nil {
			return err
		}
		return msibuild.Build(manifest, args[2], args[3])
	case len(args) == 3 && args[0] == "inspect":
		if err := os.MkdirAll(args[2], 0700); err != nil {
			return err
		}
		cab, err := os.Create(filepath.Join(args[2], "payload.cab"))
		if err != nil {
			return err
		}
		tables, err := msibuild.Inspect(args[1], cab)
		if err = errors.Join(err, cab.Close()); err != nil {
			return err
		}
		return json.NewEncoder(out).Encode(tables)
	default:
		return errors.New("expected build MANIFEST SOURCE OUTPUT or inspect MSI DIRECTORY")
	}
}
func main() {
	if err := run(os.Args[1:], os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
