"""Python port of Sources/Cadence.swift, used only to classify the real recordings for the cadence chart.

Names mirror the Swift ones so the two can be compared side by side. When the classifier changes in
Sources/Cadence.swift, update this file and rebuild the chart with Tools/readme-assets/build.sh.
"""
from typing import NamedTuple, Optional


class Reading(NamedTuple):
    isGameAt30: bool
    isNewFrame: bool
    generatedFrameCount: int = 0
    # Change above which a frame counts as new (floor * noiseMargin + exactRepeatThreshold). None until enough frames.
    threshold: Optional[float] = None


class Cadence:
    noiseMargin = 1.3
    duplicateSpread = 1.5
    exactRepeatThreshold = 50.0
    noiseFloorWindow = 24
    alternationWindow = 16
    minimumFrames = 12
    acceptedBreaks = 4
    backToBackMotionRatio = 0.6
    maxIntervalForGeneration = 5

    def __init__(self):
        self.changes, self.aboveFloor = [], []
        self.previousWasNew, self.lastNewChange = False, 0.0
        self.framesSinceNew, self.exactRepeatSinceNew = 0, False

    def read(self, change):
        """Takes the change of the frame that just arrived relative to the previous one."""
        cls = Cadence
        self.framesSinceNew += 1
        if change < cls.exactRepeatThreshold:
            self.exactRepeatSinceNew = True
        self.changes.append(change)
        if len(self.changes) > cls.noiseFloorWindow:
            self.changes.pop(0)
        if len(self.changes) < cls.minimumFrames:
            return Reading(False, True)

        floor = sorted(self.changes)[len(self.changes) // 4]
        threshold = floor * cls.noiseMargin + cls.exactRepeatThreshold
        isAboveFloor = change > threshold
        isNewFrame = isAboveFloor and not (self.previousWasNew and change < self.lastNewChange * cls.backToBackMotionRatio)
        self.previousWasNew = isNewFrame
        interval, hadExactRepeat = self.framesSinceNew, self.exactRepeatSinceNew
        if isNewFrame:
            self.lastNewChange, self.framesSinceNew, self.exactRepeatSinceNew = change, 0, False

        self.aboveFloor.append(isAboveFloor)
        if len(self.aboveFloor) > cls.alternationWindow:
            self.aboveFloor.pop(0)
        if len(self.aboveFloor) < cls.minimumFrames:
            return Reading(False, isNewFrame, 0, threshold)

        flips = sum(1 for i in range(1, len(self.aboveFloor)) if self.aboveFloor[i] != self.aboveFloor[i - 1])
        if flips < len(self.aboveFloor) - 1 - cls.acceptedBreaks:
            return Reading(False, isNewFrame, 0, threshold)

        duplicates = [c for c, above in zip(self.changes[-len(self.aboveFloor):], self.aboveFloor)
                      if not above and c > cls.exactRepeatThreshold]
        clustered = (max(duplicates) if duplicates else 0) <= (min(duplicates) if duplicates else 0) * cls.duplicateSpread
        generated = Cadence.generatedFrameCount(interval, hadExactRepeat) if clustered and isNewFrame else 0
        return Reading(clustered, isNewFrame, generated, threshold)

    @staticmethod
    def generatedFrameCount(interval, hadExactRepeat):
        if interval > Cadence.maxIntervalForGeneration:
            return 0
        return 2 if interval == 3 and not hadExactRepeat else 1


def classify(path):
    """Returns the recording's change values (square roots of the changes, as stored) and one Reading per frame."""
    values = [float(line) for line in open(path) if line.strip()]
    cadence = Cadence()
    return values, [cadence.read(v * v) for v in values]
