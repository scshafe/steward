// Limit the complete owner input, in UTF-16 units, before building a live
// snapshot. The adapter and its isolated worker also enforce this boundary.
export const maxInputUnits = 32_000;
