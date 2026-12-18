<template>
  <div class="graphs-view">
    <div class="graphs-header">
      <div>
        <h1>Model graphs</h1>
        <p class="graphs-subtitle">
          Derivation chains and usage navigation across the package
        </p>
      </div>
      <div class="graphs-tabs" role="tablist" aria-label="Graph views">
        <button
          class="tab-btn"
          :class="{ active: activeTab === 'usage' }"
          role="tab"
          :aria-selected="activeTab === 'usage'"
          @click="activeTab = 'usage'"
        >
          Usage
          <span class="tab-count">{{ rankedTypes.length }}</span>
        </button>
        <button
          class="tab-btn"
          :class="{ active: activeTab === 'derivation' }"
          role="tab"
          :aria-selected="activeTab === 'derivation'"
          @click="activeTab = 'derivation'"
        >
          Derivation
          <span class="tab-count">{{ chainTypes.length }}</span>
        </button>
        <button
          class="tab-btn"
          :class="{ active: activeTab === 'dependencies' }"
          role="tab"
          :aria-selected="activeTab === 'dependencies'"
          @click="activeTab = 'dependencies'"
        >
          Dependencies
          <span class="tab-count">{{ dependencyEdges.length }}</span>
        </button>
        <button
          class="tab-btn"
          :class="{ active: activeTab === 'coverage' }"
          role="tab"
          :aria-selected="activeTab === 'coverage'"
          @click="activeTab = 'coverage'"
        >
          Coverage
          <span class="tab-count">{{ coverageTotal }}</span>
        </button>
      </div>
    </div>

    <!-- Usage tab: types ranked by how many components reference them -->
    <div v-if="activeTab === 'usage'" class="graphs-content">
      <p v-if="rankedTypes.length === 0" class="graphs-empty">
        No usage data in this package.
      </p>
      <div
        v-for="entry in rankedTypes"
        :key="entry.name"
        class="usage-row card"
      >
        <button
          class="usage-toggle"
          :aria-expanded="expanded === entry.name"
          @click="toggleExpanded(entry.name)"
        >
          <span class="usage-caret">{{ expanded === entry.name ? '▾' : '▸' }}</span>
        </button>
        <button class="usage-type-link" @click="openType(entry.name, entry.refs[0])">
          {{ entry.name }}
        </button>
        <span class="usage-count" :title="`${entry.refs.length} referencing components`">
          {{ entry.refs.length }}
        </span>
        <div v-if="expanded === entry.name" class="usage-refs">
          <button
            v-for="(ref, i) in entry.refs"
            :key="`${ref.by}-${ref.name}-${ref.schema}-${i}`"
            class="usage-ref"
            @click="openType(ref.name, ref)"
          >
            <span :class="['badge', `badge-${ref.by}`]">{{ ref.by }}</span>
            <span class="usage-ref-name">{{ ref.name }}</span>
            <span class="usage-ref-schema">{{ ref.schema }}</span>
          </button>
        </div>
      </div>
    </div>

    <!-- Derivation tab: every type with a chain to its root -->
    <div v-else-if="activeTab === 'derivation'" class="graphs-content">
      <p v-if="chainTypes.length === 0" class="graphs-empty">
        No derivation chains in this package.
      </p>
      <div
        v-for="entry in chainTypes"
        :key="entry.name"
        class="chain-row card"
      >
        <button class="usage-type-link" @click="openType(entry.name, entry.ref)">
          {{ entry.name }}
        </button>
        <div class="chain-steps" aria-label="Derivation chain">
          <template v-for="(hop, i) in entry.chain" :key="hop">
            <span v-if="i > 0" class="chain-arrow">→</span>
            <button class="chain-hop" @click="openType(hopName(hop), hopRef(hop))">
              {{ hopName(hop) }}
            </button>
          </template>
        </div>
      </div>
    </div>

    <!-- Dependencies tab: schema include/import graph -->
    <div v-else-if="activeTab === 'dependencies'" class="graphs-content">
      <p v-if="dependencyEdges.length === 0" class="graphs-empty">
        No schema dependencies in this package.
      </p>
      <div
        v-for="group in dependencyGroups"
        :key="group.key"
        class="dependency-group card"
      >
        <h2 class="dependency-source">{{ group.from_name }}</h2>
        <ul class="dependency-list">
          <li
            v-for="(edge, i) in group.edges"
            :key="`${group.key}-${edge.kind}-${i}`"
            class="dependency-edge"
          >
            <span :class="['badge', `badge-${edge.kind}`]">{{ edge.kind }}</span>
            <button
              v-if="edge.to_name"
              class="usage-type-link dependency-target"
              @click="openSchema(edge.to)"
            >
              {{ edge.to_name }}
            </button>
            <span v-else class="dependency-unresolved">
              {{ edge.schema_location || edge.to_namespace || '(unresolved)' }}
            </span>
          </li>
        </ul>
      </div>
    </div>

    <!-- Coverage tab: types reachable from entrypoints -->
    <div v-else class="graphs-content">
      <p v-if="!coverage" class="graphs-empty">
        No coverage data in this package.
      </p>
      <template v-else>
        <div class="coverage-summary card">
          <div class="coverage-stat">
            <span class="coverage-stat-value">{{ coverage.summary.coverage_percentage }}%</span>
            <span class="coverage-stat-label">coverage</span>
          </div>
          <div class="coverage-stat">
            <span class="coverage-stat-value">{{ coverage.summary.used_types }}</span>
            <span class="coverage-stat-label">used</span>
          </div>
          <div class="coverage-stat">
            <span class="coverage-stat-value">{{ coverage.summary.total_types }}</span>
            <span class="coverage-stat-label">total types</span>
          </div>
          <div class="coverage-stat">
            <span class="coverage-stat-value">{{ coverage.summary.unused_types }}</span>
            <span class="coverage-stat-label">unused</span>
          </div>
        </div>
        <div
          v-for="row in namespaceCoverage"
          :key="row.namespace"
          class="coverage-row card"
        >
          <span class="coverage-ns">{{ row.namespace }}</span>
          <span class="coverage-counts">{{ row.used }} / {{ row.total }}</span>
          <span class="coverage-pct">{{ row.coverage_percentage }}%</span>
        </div>
        <template v-if="unusedTypes.length > 0">
          <h2 class="coverage-section-title">Unused types ({{ unusedTypes.length }})</h2>
          <div
            v-for="type in unusedTypes"
            :key="type.clark_key"
            class="unused-row card"
          >
            <span :class="['badge', `badge-${type.category}`]">{{ type.category }}</span>
            <button class="usage-type-link" @click="openType(type.name, undefined)">
              {{ type.name }}
            </button>
            <span class="unused-ns">{{ type.namespace }}</span>
          </div>
        </template>
      </template>
    </div>
  </div>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue'
import { useRoute } from 'vue-router'
import { useSchemaStore } from '@/stores/schemaStore'
import { useUiStore } from '@/stores/uiStore'
import type { DependencyEdge, UsageRef } from '@/types'

const schemaStore = useSchemaStore()
const uiStore = useUiStore()
const route = useRoute()

type GraphTab = 'usage' | 'derivation' | 'dependencies' | 'coverage'
const requestedTab = typeof route.query.tab === 'string' ? route.query.tab : ''
const initialTab: GraphTab = (['usage', 'derivation', 'dependencies', 'coverage'] as string[]).includes(requestedTab)
  ? requestedTab as GraphTab
  : 'usage'

const activeTab = ref<GraphTab>(initialTab)
const expanded = ref<string | null>(null)

const usage = computed(() => schemaStore.usage)
const coverage = computed(() => schemaStore.coverage)
const dependencyEdges = computed<DependencyEdge[]>(() => schemaStore.dependencies.edges ?? [])
const coverageTotal = computed(() => coverage.value?.summary.total_types ?? 0)

interface RankedEntry {
  name: string
  refs: UsageRef[]
}

const rankedTypes = computed<RankedEntry[]>(() =>
  Object.entries(usage.value)
    .map(([name, refs]) => ({ name, refs }))
    .filter(e => e.refs.length > 0)
    .sort((a, b) => b.refs.length - a.refs.length || a.name.localeCompare(b.name))
)

interface ChainEntry {
  name: string
  chain: string[]
  ref: UsageRef
}

interface DependencyGroup {
  key: string
  from_name: string
  edges: DependencyEdge[]
}

const dependencyGroups = computed<DependencyGroup[]>(() => {
  const groups = new Map<string, DependencyGroup>()
  for (const edge of dependencyEdges.value) {
    const key = edge.from || edge.from_name
    let group = groups.get(key)
    if (!group) {
      group = { key, from_name: edge.from_name || edge.from || '(unknown)', edges: [] }
      groups.set(key, group)
    }
    group.edges.push(edge)
  }
  return Array.from(groups.values())
})

interface NamespaceCoverageRow {
  namespace: string
  total: number
  used: number
  coverage_percentage: number
}

const namespaceCoverage = computed<NamespaceCoverageRow[]>(() => {
  const data = coverage.value?.by_namespace ?? {}
  return Object.entries(data)
    .map(([namespace, row]) => ({ namespace, ...row }))
    .sort((a, b) => a.namespace.localeCompare(b.namespace))
})

const unusedTypes = computed(() => coverage.value?.unused_type_details ?? [])

function openSchema(schemaId: string | null | undefined) {
  if (!schemaId) return
  schemaStore.selectSchema(schemaId)
  uiStore.openDetailPanel()
}

const chainTypes = computed<ChainEntry[]>(() => {
  const entries: ChainEntry[] = []
  Object.entries(schemaStore.hierarchy).forEach(([name, h]) => {
    if (!h.chain || h.chain.length === 0) return
    const ref = usage.value[name]?.[0] ?? { by: 'derivation', name, schema: '' }
    entries.push({ name, chain: h.chain, ref })
  })
  return entries.sort((a, b) => a.name.localeCompare(b.name))
})

function toggleExpanded(name: string) {
  expanded.value = expanded.value === name ? null : name
}

// The hop text is "Child --> Parent"; hops navigate to the parent side.
function hopName(hop: string): string {
  return hop.split('-->').pop()?.trim() ?? hop
}

function hopRef(hop: string): UsageRef {
  const name = hopName(hop)
  return usage.value[name]?.[0] ?? { by: 'derivation', name, schema: '' }
}

function openType(name: string, ref: UsageRef | undefined) {
  if (!name) return
  const target = findComponent(name, ref?.schema)
  if (!target) return
  schemaStore.selectSchema(target.schemaId)
  schemaStore.selectType(target.typeId)
  uiStore.openDetailPanel()
}

interface ComponentTarget {
  schemaId: string
  typeId: string
}

function findComponent(name: string, schemaHint?: string): ComponentTarget | null {
  const schemas = schemaStore.schemas
  const scoped = schemaHint ? schemas.filter(s => s.name === schemaHint) : schemas
  const pools = scoped.length > 0 ? scoped : schemas
  for (const schema of pools) {
    const complex = schema.complex_types?.find(t => t.name === name)
    if (complex) return { schemaId: schema.id, typeId: complex.id }
    const simple = schema.simple_types?.find(t => t.name === name)
    if (simple) return { schemaId: schema.id, typeId: simple.id }
  }
  return null
}
</script>

<style scoped>
.graphs-view {
  padding: 1.5rem 2rem;
  max-width: 60rem;
  margin: 0 auto;
}

.graphs-header {
  display: flex;
  justify-content: space-between;
  align-items: flex-start;
  gap: 1rem;
  margin-bottom: 1.25rem;
  flex-wrap: wrap;
}

.graphs-header h1 {
  margin: 0 0 0.25rem;
  font-size: 1.4rem;
}

.graphs-subtitle {
  margin: 0;
  color: var(--text-secondary);
  font-size: 0.85rem;
}

.graphs-tabs {
  display: flex;
  gap: 0.5rem;
}

.graphs-tabs .tab-btn {
  background: var(--bg-secondary);
  border: 1px solid var(--border-light);
  color: var(--text-secondary);
  padding: 0.35rem 0.8rem;
  border-radius: 6px;
  cursor: pointer;
  font-size: 0.88rem;
}

.graphs-tabs .tab-btn:hover {
  background: var(--bg-hover);
}

.graphs-tabs .tab-btn.active {
  background: var(--color-accent-alpha);
  border-color: var(--color-accent);
  color: var(--color-accent-text);
  font-weight: 600;
}

.graphs-empty {
  color: var(--text-secondary);
  padding: 2rem 0;
  text-align: center;
}

.usage-row,
.chain-row {
  display: flex;
  align-items: center;
  gap: 0.6rem;
  padding: 0.55rem 0.8rem;
  margin-bottom: 0.45rem;
  flex-wrap: wrap;
}

.usage-toggle {
  background: none;
  border: none;
  cursor: pointer;
  padding: 0 0.15rem;
  color: var(--text-secondary);
}

.usage-caret {
  font-size: 0.8rem;
}

.usage-type-link {
  background: none;
  border: none;
  color: var(--color-accent-text);
  cursor: pointer;
  font-weight: 600;
  font-size: 0.92rem;
  padding: 0;
}

.usage-type-link:hover {
  text-decoration: underline;
}

.usage-count {
  margin-left: auto;
  background: var(--color-accent-alpha);
  color: var(--color-accent-text);
  border-radius: 999px;
  padding: 0.1rem 0.55rem;
  font-size: 0.78rem;
  font-weight: 600;
}

.usage-refs {
  flex-basis: 100%;
  display: flex;
  flex-direction: column;
  gap: 0.25rem;
  padding: 0.4rem 0 0.2rem 1.4rem;
}

.usage-ref {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  background: none;
  border: none;
  padding: 0.15rem 0.3rem;
  cursor: pointer;
  text-align: left;
  border-radius: 4px;
}

.usage-ref:hover {
  background: var(--bg-hover);
}

.usage-ref-name {
  font-size: 0.88rem;
}

.usage-ref-schema {
  color: var(--text-secondary);
  font-size: 0.78rem;
  margin-left: auto;
}

.badge {
  font-size: 0.68rem;
  padding: 0.1rem 0.4rem;
  border-radius: 4px;
  background: var(--bg-secondary);
  color: var(--text-secondary);
  text-transform: capitalize;
}

.badge-element {
  background: var(--color-accent-alpha);
  color: var(--color-accent-text);
}

.badge-derivation {
  background: rgba(46, 125, 50, 0.15);
  color: var(--color-derivation-text);
}

.badge-import {
  background: var(--color-accent-alpha);
  color: var(--color-accent-text);
}

.badge-include {
  background: rgba(46, 125, 50, 0.15);
  color: var(--color-derivation-text);
}

.dependency-group {
  padding: 0.65rem 0.9rem;
  margin-bottom: 0.6rem;
}

.dependency-source {
  margin: 0 0 0.4rem;
  font-size: 0.95rem;
}

.dependency-list {
  list-style: none;
  margin: 0;
  padding: 0 0 0 0.4rem;
  display: flex;
  flex-direction: column;
  gap: 0.3rem;
}

.dependency-edge {
  display: flex;
  align-items: center;
  gap: 0.5rem;
}

.dependency-unresolved {
  color: var(--text-secondary);
  font-size: 0.85rem;
}

.coverage-summary {
  display: flex;
  gap: 1.5rem;
  padding: 0.8rem 1rem;
  margin-bottom: 0.6rem;
  flex-wrap: wrap;
}

.coverage-stat {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
}

.coverage-stat-value {
  font-size: 1.25rem;
  font-weight: 700;
}

.coverage-stat-label {
  font-size: 0.75rem;
  color: var(--text-secondary);
}

.coverage-row {
  display: flex;
  align-items: center;
  gap: 0.75rem;
  padding: 0.5rem 0.8rem;
  margin-bottom: 0.4rem;
}

.coverage-ns {
  font-size: 0.85rem;
  overflow-wrap: anywhere;
}

.coverage-counts,
.coverage-pct {
  margin-left: auto;
  color: var(--text-secondary);
  font-size: 0.8rem;
}

.coverage-pct {
  margin-left: 0.75rem;
  font-weight: 600;
}

.coverage-section-title {
  font-size: 1rem;
  margin: 1rem 0 0.5rem;
}

.unused-row {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  padding: 0.45rem 0.8rem;
  margin-bottom: 0.35rem;
}

.unused-ns {
  margin-left: auto;
  color: var(--text-secondary);
  font-size: 0.78rem;
  overflow-wrap: anywhere;
}

.chain-steps {
  display: flex;
  align-items: center;
  gap: 0.35rem;
  flex-wrap: wrap;
}

.chain-arrow {
  color: var(--text-secondary);
}

.chain-hop {
  background: none;
  border: none;
  color: var(--color-accent-text);
  cursor: pointer;
  font-size: 0.88rem;
  padding: 0;
}

.chain-hop:hover {
  text-decoration: underline;
}
</style>
