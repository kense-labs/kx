"""Check local shape agreement between clean, registered KX depth exposures."""

WIDTH, HEIGHT = 128, 96
TOLERANCE = 0.025  # metres, the per-ray match tolerance in depth_control.compare


def _patch(expected, observed, *, live=False):
    """Largest same-direction unsupported foreground patch in a 2×2 pixel block."""
    if len(expected) != WIDTH * HEIGHT or len(observed) != WIDTH * HEIGHT:
        raise ValueError("invalid_depth_plane")
    blocks = {}
    largest = 0
    for i, (a, b) in enumerate(zip(expected, observed)):
        # Missing live depth can be random sensor loss. A clean audit
        # compares both silhouettes, including one-sided returns.
        if b is None and (a is None or live):
            continue
        if a is not None and b is not None and abs(a - b) <= TOLERANCE:
            continue

        # A nearer surface hides whatever is behind it. Test only that surface,
        # so revealing previously occluded background is not a second defect.
        missing = b is None or (a is not None and a < b)
        near, other = (a, observed) if missing else (b, expected)
        y, x = divmod(i, WIDTH)
        if any(
            z is not None and abs(z - near) <= TOLERANCE
            for row in range(max(0, y - 1), min(HEIGHT, y + 2))
            for z in other[row * WIDTH + max(0, x - 1) : row * WIDTH + min(WIDTH, x + 2)]
        ):
            continue

        # A thin shifted silhouette can leave a line of isolated disagreements.
        # Count additions and omissions separately in overlapping square blocks.
        for top in range(max(0, y - 1), min(HEIGHT - 1, y + 1)):
            for left in range(max(0, x - 1), min(WIDTH - 1, x + 1)):
                key = top, left, missing
                count = blocks.get(key, 0) + 1
                if count == 4:
                    return 4
                blocks[key] = count
                largest = max(largest, count)
    return largest


def conflicts(goal, observed, *, live=False):
    """Require a full unsupported block, or three and two corners in distinct views.

    A match cannot certify pose when a part is symmetric, hidden or subpixel.
    Noisy scans can trigger an inspection. Only clean scans enter final grading.
    """
    sizes = sorted(
        (_patch(goal[v]["distances"], observed[v]["distances"], live=live) for v in ("v0", "v1", "v2")),
        reverse=True,
    )
    return sizes[0] == 4 or (sizes[0] >= 3 and sizes[1] >= 2)
