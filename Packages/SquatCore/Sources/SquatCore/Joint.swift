/// Body landmarks SquatCore consumes. Note that Vision's hip joint approximates
/// the hip crease, not the greater trochanter; depth results inherit that bias.
public enum Joint: Sendable, Hashable, CaseIterable {
    case nose, neck
    case leftShoulder, rightShoulder
    case leftHip, rightHip
    case leftKnee, rightKnee
    case leftAnkle, rightAnkle
}

/// Which side of the body is facing the camera / used for measurement.
public enum Side: Sendable, Hashable {
    case left, right
}
