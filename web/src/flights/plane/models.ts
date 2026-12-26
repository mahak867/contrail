/** The aircraft types with a 3D model of their own (sky/scene/planes.ts, which brings the 3D library with it and so is
 *  only loaded to show one). test/pass.test.ts keeps the two lists the same. */
const OWN = new Set(["B789", "A21N", "A321", "B739", "A359", "B77W", "B38M", "E75L", "E75S"]);
export const hasModel = (type: string | undefined): type is string => type !== undefined && OWN.has(type);
