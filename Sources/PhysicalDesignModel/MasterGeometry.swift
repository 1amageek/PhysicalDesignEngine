extension ProcessRules.Master {
    /// Returns the area that the master covers at a pose.
    public func outline(at pose: PhysicalState.Instance.Pose) -> Rect {
        let isRotated = pose.orientation.isRotated
        return Rect(pose.at.x, pose.at.y, pose.at.x + (isRotated ? height : width), pose.at.y + (isRotated ? width : height))
    }

    /// Returns a rectangle of the master at a pose.
    public func place(_ rect: Rect, at pose: PhysicalState.Instance.Pose) -> Rect {
        pose.orientation.apply(rect, width: width, height: height).offset(by: pose.at)
    }
}
