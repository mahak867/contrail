import CoreGraphics

/// Airport codes on the home map print on top of each other where airports sit close together at the current zoom
/// (London, Amsterdam and Frankfurt on a globe). This groups the airports whose labels would overlap on screen: the
/// busiest one keeps its code plus a count ("LHR +2"), the rest keep only their dot. Zooming in spreads the points out,
/// so the groups split up on their own.
enum MapLabelGroups {
    struct Item: Equatable {
        var code: String
        /// Where the airport sits on screen, in points.
        var point: CGPoint
        /// How many shown flights use the airport; the busiest airport leads its group.
        var weight: Int
    }

    struct Group: Equatable {
        var lead: String
        /// Every airport in the group, the lead first.
        var members: [String]
        var hiddenCount: Int { members.count - 1 }
    }

    /// Groups airports whose label boxes (`box`, centred on each point) would overlap. Busiest airports first, then by
    /// code, so the same map always gives the same groups. Each airport joins the first lead it overlaps.
    static func groups(_ items: [Item], box: CGSize) -> [Group] {
        let ordered = items.sorted { a, b in
            a.weight != b.weight ? a.weight > b.weight : a.code < b.code
        }
        var groups: [Group] = []
        var leadPoints: [CGPoint] = []
        for item in ordered {
            let hit = leadPoints.firstIndex { p in
                abs(p.x - item.point.x) < box.width && abs(p.y - item.point.y) < box.height
            }
            if let i = hit {
                groups[i].members.append(item.code)
            } else {
                groups.append(Group(lead: item.code, members: [item.code]))
                leadPoints.append(item.point)
            }
        }
        return groups
    }

    /// Which airports show a label, and how many others each label stands for. Airports left out show only a dot.
    static func labelCounts(_ groups: [Group]) -> [String: Int] {
        var out: [String: Int] = [:]
        for g in groups { out[g.lead] = g.hiddenCount }
        return out
    }
}
