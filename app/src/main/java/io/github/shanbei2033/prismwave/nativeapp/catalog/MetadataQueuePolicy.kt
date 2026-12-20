package io.github.shanbei2033.prismwave.nativeapp.catalog

internal fun nextAutomaticMetadataTrack(
    catalogOrder: List<String>,
    currentId: String?,
    visibleIds: List<String>,
    dueIds: Set<String>,
    excluded: Set<String> = emptySet(),
): String? = nextAutomaticMetadataTracks(catalogOrder, currentId, visibleIds, dueIds, limit = 1, excluded = excluded).firstOrNull()

internal fun nextAutomaticMetadataTracks(
    catalogOrder: List<String>,
    currentId: String?,
    visibleIds: List<String>,
    dueIds: Set<String>,
    limit: Int,
    excluded: Set<String> = emptySet(),
): List<String> {
    if (limit <= 0) return emptyList()
    val catalog = catalogOrder.asSequence().filter(String::isNotBlank).distinct().toList()
    if (catalog.isEmpty() || dueIds.isEmpty()) return emptyList()

    val catalogIds = catalog.toHashSet()
    val priorityOrder = buildList(catalog.size) {
        currentId?.takeIf { it in catalogIds }?.let(::add)
        visibleIds.filterTo(this) { it in catalogIds }
        addAll(catalog)
    }.distinct()

    return priorityOrder.asSequence()
        .filter { it in dueIds && it !in excluded }
        .take(limit)
        .toList()
}
