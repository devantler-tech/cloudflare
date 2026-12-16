// Command check-native-workspace-list verifies that one R2 object listing is complete
// and holds exactly the expected keys: none, or the witness bucket's two staged objects.
package main

import (
	"bytes"
	"encoding/xml"
	"fmt"
	"io"
	"os"
	"slices"
	"strconv"
)

func completeObjectListing(raw []byte, bucket, prefix string, expected []string) bool {
	if len(raw) > 1<<20 {
		return false
	}
	var listing struct {
		XMLName   xml.Name `xml:"ListBucketResult"`
		Names     []string `xml:"Name"`
		Prefixes  []string `xml:"Prefix"`
		Truncated []string `xml:"IsTruncated"`
		KeyCounts []string `xml:"KeyCount"`
		Contents  []struct {
			Keys []string `xml:"Key"`
		} `xml:"Contents"`
		CommonPrefixes []struct{} `xml:"CommonPrefixes"`
		Next           []string   `xml:"NextContinuationToken"`
	}
	d := xml.NewDecoder(bytes.NewReader(raw))
	if d.Decode(&listing) != nil || len(listing.Names) != 1 || listing.Names[0] != bucket ||
		len(listing.Prefixes) != 1 || listing.Prefixes[0] != prefix ||
		len(listing.Truncated) != 1 || listing.Truncated[0] != "false" ||
		len(listing.Contents) != len(expected) || len(listing.CommonPrefixes) != 0 || len(listing.Next) != 0 {
		return false
	}
	if prefix == "" && (len(listing.KeyCounts) != 1 || listing.KeyCounts[0] != strconv.Itoa(len(expected))) {
		return false
	}
	keys := make([]string, 0, len(listing.Contents))
	for _, entry := range listing.Contents {
		if len(entry.Keys) != 1 {
			return false
		}
		keys = append(keys, entry.Keys[0])
	}
	slices.Sort(keys)
	if !slices.Equal(keys, expected) {
		return false
	}
	for {
		token, err := d.Token()
		if err == io.EOF {
			return true
		}
		if err != nil {
			return false
		}
		whitespace, ok := token.(xml.CharData)
		if !ok || len(bytes.TrimSpace(whitespace)) != 0 {
			return false
		}
	}
}

func main() {
	var expected []string
	contents := "empty"
	switch {
	case len(os.Args) == 3:
	case len(os.Args) == 4 && os.Args[1] == "world-at-ruin-witness-discovery" && os.Args[2] == "" && os.Args[3] == "--witness-staged":
		expected = []string{".well-known/openid-configuration", "keys"}
		contents = "staged"
	default:
		os.Exit(2)
	}
	raw, err := io.ReadAll(io.LimitReader(os.Stdin, (1<<20)+1))
	if err != nil || !completeObjectListing(raw, os.Args[1], os.Args[2], expected) {
		fmt.Fprintln(os.Stderr, "NATIVE_WORKSPACE_LIST=UNVERIFIED")
		os.Exit(2)
	}
	fmt.Printf("NATIVE_WORKSPACE_LIST=VERIFIED contents=%s pages=complete\n", contents)
}
