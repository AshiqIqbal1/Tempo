package models

// Page is one page of a keyset-paginated list. Next is the cursor to pass as
// ?after= to get the following page, and is null on the last page. Items is
// never nil, so an empty list encodes as [] rather than null.
type Page[T any] struct {
	Items []T     `json:"items"`
	Next  *string `json:"next"`
}
