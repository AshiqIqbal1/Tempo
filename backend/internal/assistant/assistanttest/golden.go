package assistanttest

import "github.com/AshiqIqbal1/Tempo/backend/internal/assistant"

// Golden is the library behind the golden request set: 40 tracks by 20 artists
// with genre tags, two albums that share a title, jazz, classical and ambient
// music for mood requests, and a listening history in which the top two tracks
// are close, so that "my favourite song" is ambiguous. The ids are fixed: the
// golden scenarios name them.
func Golden() *Library {
	type album struct {
		id            int64
		title, artist string
		year          int
		genre         string
	}
	albums := map[int64]album{
		1: {1, "OK Computer", "Radiohead", 1997, "Alternative Rock"}, 2: {2, "In Rainbows", "Radiohead", 2007, "Alternative Rock"},
		3: {3, "Random Access Memories", "Daft Punk", 2013, "Electronic"}, 4: {4, "Discovery", "Daft Punk", 2001, "Electronic"},
		5: {5, "Nevermind", "Nirvana", 1991, "Grunge"}, 6: {6, "In Utero", "Nirvana", 1993, "Grunge"},
		7: {7, "Abbey Road", "The Beatles", 1969, "Rock"}, 8: {8, "Revolver", "The Beatles", 1966, "Rock"},
		9: {9, "21", "Adele", 2011, "Pop"}, 10: {10, "Kind of Blue", "Miles Davis", 1959, "Jazz"},
		11: {11, "(What's the Story) Morning Glory?", "Oasis", 1995, "Britpop"},
		12: {12, "Greatest Hits", "Queen", 1981, "Rock"}, 13: {13, "Greatest Hits", "ABBA", 1992, "Pop"},
		14: {14, "Heroes", "David Bowie", 1977, "Rock"}, 15: {15, "Space Oddity", "David Bowie", 1969, "Rock"},
		16: {16, "Suite bergamasque", "Claude Debussy", 1905, "Classical"}, 17: {17, "Gymnopédies", "Erik Satie", 1888, "Classical"},
		18: {18, "Weightless", "Marconi Union", 2011, "Ambient"}, 19: {19, "Time Out", "Dave Brubeck", 1959, "Jazz"},
		20: {20, "Power, Corruption & Lies", "New Order", 1983, "Synth-pop"},
	}
	rows := []struct {
		id    int64
		title string
		album int64
	}{
		{1, "Airbag", 1}, {2, "Paranoid Android", 1}, {3, "Karma Police", 1}, {4, "No Surprises", 1},
		{5, "15 Step", 2}, {6, "Nude", 2}, {7, "Reckoner", 2},
		{8, "Get Lucky", 3}, {9, "Instant Crush", 3}, {10, "Lose Yourself to Dance", 3},
		{11, "One More Time", 4}, {12, "Digital Love", 4}, {13, "Harder, Better, Faster, Stronger", 4},
		{14, "Smells Like Teen Spirit", 5}, {15, "Come As You Are", 5}, {16, "Lithium", 5},
		{17, "Heart-Shaped Box", 6}, {18, "All Apologies", 6},
		{19, "Come Together", 7}, {20, "Something", 7}, {21, "Here Comes the Sun", 7},
		{22, "Taxman", 8}, {23, "Eleanor Rigby", 8},
		{24, "Rolling in the Deep", 9}, {25, "Someone Like You", 9},
		{26, "So What", 10}, {27, "Blue in Green", 10},
		{28, "Wonderwall", 11}, {29, "Champagne Supernova", 11},
		{30, "Don't Stop Me Now", 12}, {31, "Bohemian Rhapsody", 12},
		{32, "Dancing Queen", 13}, {33, "Mamma Mia", 13},
		{34, "Heroes", 14}, {35, "Space Oddity", 15},
		{36, "Clair de Lune", 16}, {37, "Gymnopédie No. 1", 17},
		{38, "Weightless", 18}, {39, "Take Five", 19}, {40, "Blue Monday", 20},
	}
	lib := NewLibrary().WithGenre()
	byID := map[int64]assistant.Track{}
	for _, r := range rows {
		a := albums[r.album]
		t := assistant.Track{ID: r.id, Title: r.title, Artist: a.artist, Album: a.title, AlbumID: a.id, Year: a.year, Seconds: 180 + int(r.id), Genre: a.genre}
		lib.Add(t)
		byID[r.id] = t
	}
	row := func(id int64, plays, days int) assistant.HistoryRow {
		t := byID[id]
		return assistant.HistoryRow{Track: &t, Plays: plays, LastPlayedDaysAgo: days}
	}
	artist := func(name string, plays, days int) assistant.HistoryRow {
		return assistant.HistoryRow{Name: name, Plays: plays, LastPlayedDaysAgo: days}
	}
	return lib.
		WithHistory(row(3, 42, 1), row(8, 40, 0), row(28, 12, 3), row(34, 7, 9), row(38, 5, 0)).
		WithHistoryBy("tracks", row(3, 42, 1), row(8, 40, 0), row(28, 12, 3), row(34, 7, 9), row(38, 5, 0)).
		WithHistoryBy("artists", artist("Radiohead", 90, 1), artist("Daft Punk", 40, 0), artist("Oasis", 12, 3)).
		WithHistoryBy("recent", row(38, 3, 0), row(8, 1, 1), row(3, 1, 1))
}
