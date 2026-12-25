"""Decode KX contact switch transitions, including two edges in one observation."""

FIELDS = {"down", "count", "pressed_at", "released_at"}


def valid_switches(switches, tick):
    if type(tick) is not int or tick < 0 or not isinstance(switches, dict) or not 1 <= len(switches) <= 32:
        return False
    for state in switches.values():
        if not isinstance(state, dict) or state.keys() != FIELDS or type(state["down"]) is not bool:
            return False
        count, start, stop = state["count"], state["pressed_at"], state["released_at"]
        if any(type(v) is not int for v in (count, start, stop)) or not 0 <= count <= (tick + 1) // 2:
            return False
        if count == 0:
            if state["down"] or start != -1 or stop != -1:
                return False
        elif state["down"]:
            if not (1 <= start <= tick and (stop == -1 if count == 1 else 1 <= stop < start)):
                return False
        elif not 1 <= start < stop <= tick:
            return False
    return True


class Edges:
    """Require an initial frame, stable names and every intermediate edge."""

    def __init__(self):
        self.tick = -1
        self.previous = {}

    def observe(self, row):
        if not isinstance(row, dict) or row.get("ok") is not True or row.get("hz") != 120:
            raise ValueError("Expected a KX observation at 120 Hz")
        tick = row.get("tick")
        switches = row.get("switches")
        if not valid_switches(switches, tick):
            raise ValueError("Invalid switch observation")
        if self.tick == -1:
            if tick != 0:
                raise ValueError("Missing initial observation")
        elif tick < self.tick or self.previous.keys() != switches.keys():
            raise ValueError("Reset or changed switch list")
        edges = []
        for key, old in self.previous.items():
            current = switches[key]
            change = current["count"] - old["count"]
            releases = change + int(old["down"]) - int(current["down"])
            for name, amount, down in (("pressed_at", change, True), ("released_at", releases, False)):
                stamp = current[name]
                if amount == 1 and stamp > self.tick:
                    edges.append((stamp, key, down))
                elif amount != 0 or stamp != old[name]:
                    raise ValueError(f"Missing or inconsistent switch edge for {key} at tick {tick}")
        self.previous = {key: dict(s) for key, s in switches.items()}
        self.tick = tick
        return sorted(edges)
