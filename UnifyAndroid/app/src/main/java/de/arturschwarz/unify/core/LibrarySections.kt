package de.arturschwarz.unify.core

/** The library's movable sections, in the order chosen. */
enum class SidebarSection(val title: String) {
    spotify("Spotify"),
    youtubeMusic("YouTube Music"),
    soundCloud("SoundCloud"),
    local("Local Playlists"),
    files("Local Audio Files");

    enum class Direction { up, down }

    companion object {
        /**
         * The saved order with every section present once: unknown names are dropped, and sections the
         * saved order does not know go last in their default place.
         */
        fun arranged(saved: List<String>): List<SidebarSection> {
            val known = saved.mapNotNull { name -> entries.firstOrNull { it.name == name } }.distinct()
            return known + entries.filter { it !in known }
        }

        /** [order] with [section] swapped past its neighbour in [direction] among the sections shown. */
        fun moving(section: SidebarSection, direction: Direction, order: List<SidebarSection>, shown: Set<SidebarSection>): List<SidebarSection> {
            val index = order.indexOf(section)
            if (index < 0) return order
            val result = order.toMutableList()
            val step = if (direction == Direction.up) -1 else 1
            var target = index + step
            while (target in result.indices && result[target] !in shown) target += step
            if (target !in result.indices) return order
            result[index] = result[target].also { result[target] = result[index] }
            return result
        }

        /** [order] with [section] first or last. */
        fun moving(section: SidebarSection, edge: Direction, order: List<SidebarSection>): List<SidebarSection> {
            val result = order.filter { it != section }.toMutableList()
            if (edge == Direction.up) result.add(0, section) else result.add(section)
            return result
        }

        /**
         * [order] with [section] at place [index] among the sections shown; the hidden ones keep their
         * places among the others.
         */
        fun placing(section: SidebarSection, index: Int, order: List<SidebarSection>, shown: Set<SidebarSection>): List<SidebarSection> {
            val result = order.filter { it != section }.toMutableList()
            val others = result.filter { it in shown }
            val before = others.getOrNull(index)?.let(result::indexOf)
            val after = others.lastOrNull()?.let(result::indexOf)
            when {
                before != null -> result.add(before, section)
                after != null -> result.add(after + 1, section)
                else -> result.add(section)
            }
            return result
        }

        /** [order] with the sections shown in the order of [shownOrder], the hidden ones keeping their places among them. */
        fun arranging(shownOrder: List<SidebarSection>, order: List<SidebarSection>, shown: Set<SidebarSection>): List<SidebarSection> {
            var result = order
            shownOrder.forEachIndexed { index, section -> result = placing(section, index, result, shown) }
            return result
        }
    }
}
