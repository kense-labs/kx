"""Glass, an original eight-bar miniature for eight physical switches at 120 Hz."""

# Each bar has eight eighth-note slots at 100 bpm. A tuple gives the onset
# slot, keys sounding together and held duration in ticks. Lowercase c is C5.
_GLASS = (
    ((0, "CE", 58), (1, "G", 27), (2, "c", 50), (3, "E", 30),
     (4, "BG", 31), (5, "A", 30), (6, "EG", 54)),
    ((0, "DF", 53), (1, "A", 28), (2, "G", 29), (3, "B", 48),
     (4, "D", 48), (5, "G", 28), (6, "F", 26), (7, "D", 26)),
    ((0, "CE", 52), (1, "G", 27), (2, "A", 50), (3, "C", 30),
     (4, "Fc", 31), (5, "A", 28), (6, "CF", 54)),
    ((0, "DG", 52), (1, "B", 30), (2, "c", 28), (3, "G", 41),
     (4, "D", 54), (5, "A", 27), (6, "GB", 33)),
    ((0, "CEc", 56), (2, "G", 28), (3, "E", 25), (4, "CA", 57),
     (5, "F", 28), (6, "G", 31), (7, "E", 23)),
    ((0, "DF", 58), (1, "A", 29), (2, "c", 30), (3, "F", 26),
     (4, "DB", 56), (5, "G", 24), (6, "A", 30), (7, "F", 24)),
    ((0, "CE", 52), (1, "G", 26), (2, "c", 51), (3, "E", 30),
     (4, "DG", 52), (5, "A", 26), (6, "FB", 57)),
    ((0, "CEc", 76), (3, "G", 28), (4, "E", 27), (5, "G", 26),
     (6, "CEc", 104)),
)


def song(name="glass"):
    """Return a fresh score. End and stop are absolute physics ticks."""
    if name != "glass":
        raise ValueError(f"unknown song {name!r}")
    events = []
    for bar, notes in enumerate(_GLASS):
        for slot, chord, length in notes:
            start = 72 + (bar * 8 + slot) * 36
            for pitch in chord:
                index = "CDEFGABc".index(pitch)
                events.append(dict(key=f"k{index}", start=start, stop=start + length))
    return dict(end=2544, tolerance=2, events=events)
