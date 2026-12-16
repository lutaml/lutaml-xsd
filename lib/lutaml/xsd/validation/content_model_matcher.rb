# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # NFA-based content model matching.
      #
      # The greedy particle walk mis-validates interleaved repeats and
      # bounded container groups (a container run is truncated by child
      # count, not iteration count). This matcher compiles the particle
      # tree into a nondeterministic automaton — occurrence constraints
      # become graph structure — and simulates it over the child list,
      # so membership is decided exactly.
      #
      # xs:all compiles to a subset automaton over its members (XSD 1.0
      # bounds every member to 0..1, so a bitmask of satisfied members is
      # a complete state space).
      #
      # Matching predicates are injected as callables, keeping the
      # automaton free of rule knowledge:
      # - element_match:      (child, element_particle) → bool
      # - wildcard_match:     (child, wildcard_particle) → bool
      # - container_particles: (sequence/choice/all) → ordered particles
      # - group_particles:    (group ref) → expanded container list
      #
      # `open_content:` (XSD 1.1 §3.9.3) relaxes the model with the
      # type's openContent wildcard: mode `suffix` appends an absorbing
      # wildcard loop after the declared particles; mode `interleave`
      # (the default) adds a wildcard self-loop at every state,
      # admitting matched elements anywhere.
      class ContentModelMatcher
        Result = Struct.new(:matched, :fail_index, :fail_reason,
                            keyword_init: true)

        UNBOUNDED = :unbounded

        # Bounded occurrence ranges beyond MAX_UNROLL compile as loops
        # (unrolling maxOccurs="1000" explodes the automaton; the
        # occurrence rule keeps the exact count). xs:all member counts
        # beyond MAX_ALL_MEMBERS fall back to a permissive unordered
        # loop — 2^n states is otherwise explosive.
        MAX_UNROLL = 16
        MAX_ALL_MEMBERS = 12

        def initialize(particles, element_match:, wildcard_match:,
                       container_particles:, group_particles:,
                       open_content: nil)
          @open_content = open_content
          @element_match = element_match
          @wildcard_match = wildcard_match
          @container_particles = container_particles
          @group_particles = group_particles
          @transitions = Hash.new { |h, k| h[k] = [] }
          @epsilons = Hash.new { |h, k| h[k] = [] }
          @accepting = []
          @memo = Hash.new do |memo, particle|
            inner = {}.compare_by_identity
            memo[particle] = inner
            inner
          end
          @memo.compare_by_identity
          @state = 0
          # Global compile order of each transition (tuple-identity
          # keyed) — the deterministic claims walk picks the earliest
          # compiled accepting transition across the state set.
          @transition_seq = {}.compare_by_identity
          @exact_all = single_exact_all(particles)
          entry, exit_state = compile_particles(particles)
          exit_state = weave_open_content(entry, exit_state)
          @accepting << exit_state
          @start = entry
        end

        # Wires the type's openContent wildcard into the compiled
        # automaton. mode `suffix` appends an unbounded wildcard loop
        # after the declared chain (its exit becomes the accepting
        # state); mode `interleave` (the default) self-loops the
        # wildcard at every compiled state so a matched element is
        # admitted anywhere. `none` — the explicit close — adds
        # nothing.
        #
        # @return [Integer] the accepting exit state
        def weave_open_content(entry, exit_state)
          wildcards = @open_content ? @open_content.wildcards : []
          return exit_state if wildcards.empty?

          mode = @open_content.mode.to_s
          if mode == "none"
            return exit_state
          end

          if mode == "suffix"
            wc_entry = next_state
            wc_exit = next_state
            @transitions[wc_entry] << [:wildcard, wildcards, wc_exit]
            @epsilons[wc_exit] << wc_entry
            @epsilons[exit_state] << wc_entry
            # Zero or more: an instance with no wildcard element still
            # ends on the plain chain exit (open001.v3).
            @epsilons[wc_entry] << wc_exit
            return wc_exit
          end

          compiled_states = (@transitions.keys + @epsilons.keys +
                            [entry, exit_state]).uniq
          compiled_states.each do |state|
            @transitions[state] << [:wildcard, wildcards, state]
          end
          exit_state
        end

        # Compile-order sequence number of a transition tuple.
        #
        # @return [Integer]
        def transition_order(kind, particle, to)
          @transition_seq[[kind, particle, to]] ||=
            (@transition_seq.size + 1)
        end

        def match(children)
          return match_exact_all(@exact_all, children) if @exact_all

          current = closure([@start])
          children.each_with_index do |child, index|
            current = advance(current, child)
            if current.empty?
              return Result.new(matched: false, fail_index: index,
                                fail_reason: :unexpected_child)
            end
          end
          if current.any? { |state| @accepting.include?(state) }
            Result.new(matched: true)
          else
            Result.new(matched: false, fail_index: children.size,
                       fail_reason: :incomplete)
          end
        end

        # Exact matching for a top-level xs:all without openContent:
        # enforces exact per-member minOccurs..maxOccurs bounds on both
        # element and wildcard members (XSD 1.1 §3.8.3, All/all304) with
        # element-over-wildcard priority (§3.8.4) and no bitmask cap.
        # Group members are pre-flattened into the member list.
        #
        # @return [Result]
        def match_exact_all(exact, children)
          members = exact.items
          if children.empty?
            if parse_occurs(exact.min_occurs, 1).zero? ||
                members.all? { |m| parse_occurs(m.min_occurs, 1).zero? }
              return Result.new(matched: true)
            end

            return Result.new(matched: false, fail_index: 0,
                              fail_reason: :incomplete)
          end

          wildcards, elements = members.partition do |m|
            m.is_a?(Lutaml::Xsd::Any) ||
              m.is_a?(Lutaml::Xml::Schema::Xsd::Any)
          end
          counts = Hash.new(0).compare_by_identity
          children.each_with_index do |child, index|
            matched = elements.find do |m|
              within_max?(m, counts) &&
                transition_accepts?(:element, m, child)
            end
            matched ||= wildcards.find do |m|
              within_max?(m, counts) &&
                transition_accepts?(:wildcard, m, child)
            end
            unless matched
              return Result.new(matched: false, fail_index: index,
                                fail_reason: :unexpected_child)
            end

            counts[matched] += 1
          end

          if members.all? { |m| counts[m] >= parse_occurs(m.min_occurs, 1) }
            Result.new(matched: true)
          else
            Result.new(matched: false, fail_index: children.size,
                       fail_reason: :incomplete)
          end
        end

        # @return [Boolean]
        def within_max?(member, counts)
          maximum = parse_max_occurs(member.max_occurs, 1)
          maximum == UNBOUNDED || counts[member] < maximum
        end

        # @return [Object, nil]
        def single_exact_all(particles)
          return nil unless particles.size == 1
          return nil if @open_content&.any

          particle = particles.first
          return nil unless particle.is_a?(Lutaml::Xsd::All) ||
            particle.is_a?(Lutaml::Xml::Schema::Xsd::All)
          return nil unless parse_max_occurs(particle.max_occurs, 1) == 1

          members = @container_particles.call(particle)
          # A GROUP whose declaration is itself an xs:all expands to a
          # nested all (XSD 1.1 §3.9.6 permits all-group inside all):
          # flatten such members so the exact matcher sees leaf
          # particles only (All/all007).
          flattened = flatten_all_members(members)
          return nil if flattened.any? do |m|
            m.is_a?(Lutaml::Xml::Schema::Xsd::Group) ||
              m.is_a?(Lutaml::Xsd::Group)
          end

          if flattened.size == 1 &&
              (flattened.first.is_a?(Lutaml::Xsd::All) ||
               flattened.first.is_a?(Lutaml::Xml::Schema::Xsd::All))
            return single_exact_all([flattened.first])
          end

          @exact_members ||= {}
          member_key = [particle.min_occurs, flattened.map(&:object_id)]
          return nil if flattened.empty?

          @exact_members[member_key] ||=
            ExactAll.new(flattened, particle.min_occurs)
          @exact_members[member_key]
        end

        # Exact per-member counting state for one resolved all (the
        # memo key is the MEMBER identity list — a repeated all compiles
        # per occurrence with fresh members).
        ExactAll = Struct.new(:items, :min_occurs)

        # The deterministic leftmost assignment: at each child the
        # EARLIEST-COMPILED accepting transition (model order) claims
        # it, occurrence bounds included — the graph structure encodes
        # them, so a 1..1 skip wildcard stops claiming after its single
        # consumption and a later element particle claims the next
        # match. Only transitions match() already DECIDED count — the
        # memo is the authority and the match predicates are never
        # re-invoked. The skip-suppression walk consults it so a child
        # a declared particle claims is assessed rather than shadowed
        # (QFE1700c1).
        #
        # @param children [Array] the SAME wrapper objects match() saw
        # @return [Hash] child → [kind, particle] (identity-keyed)
        def deterministic_claims(children)
          claims = {}.compare_by_identity
          current = closure([@start])
          children.each do |child|
            candidates = []
            current.each do |from|
              @transitions[from].each do |tuple|
                kind, particle, to = tuple
                next unless @memo[particle][child]

                candidates << [transition_order(kind, particle, to),
                               kind, particle, to]
              end
            end
            next if candidates.empty?

            _, kind, particle, to = candidates.min_by(&:first)
            claims[child] = [kind, particle]
            current = closure([to])
          end
          claims
        end

        private

        def advance(states, child)
          next_states = []
          states.each do |from|
            @transitions[from].each do |kind, particle, to|
              next unless transition_accepts?(kind, particle, child)

              next_states << to
            end
          end
          closure(next_states.uniq)
        end

        def closure(states)
          stack = states.dup
          seen = states.dup
          until stack.empty?
            from = stack.pop
            @epsilons[from].each do |to|
              next if seen.include?(to)

              seen << to
              stack << to
            end
          end
          seen
        end

        def transition_accepts?(kind, particle, child)
          per_particle = @memo[particle]
          cached = per_particle[child]
          return cached unless cached.nil?

          value = case kind
                  when :element
                    @element_match.call(child, particle)
                  when :wildcard
                    if particle.is_a?(Array)
                      particle.any? do |wildcard|
                        @wildcard_match.call(child, wildcard)
                      end
                    else
                      @wildcard_match.call(child, particle)
                    end
                  end
          per_particle[child] = value
        end

        def next_state
          @state += 1
        end

        def compile_particles(particles)
          entry = next_state
          cursor = entry
          particles.each do |particle|
            p_entry, p_exit = compile_particle(particle)
            @epsilons[cursor] << p_entry
            cursor = p_exit
          end
          [entry, cursor]
        end

        def compile_particle(particle)
          case particle
          when Lutaml::Xsd::Sequence, Lutaml::Xml::Schema::Xsd::Sequence
            compile_bounded_container(particle)
          when Lutaml::Xsd::Choice, Lutaml::Xml::Schema::Xsd::Choice
            with_occurrence(particle) do
              compile_choice_particles(@container_particles.call(particle))
            end
          when Lutaml::Xsd::All, Lutaml::Xml::Schema::Xsd::All
            # The all's own bounds wrap the member bitmask: an optional
            # all accepts the empty sequence even with mandatory
            # members (addB31).
            with_occurrence(particle) { compile_all(particle) }
          when Lutaml::Xml::Schema::Xsd::Group
            compile_group(particle)
          when Lutaml::Xsd::Any, Lutaml::Xml::Schema::Xsd::Any
            with_occurrence(particle) { leaf_fragment(:wildcard, particle) }
          else
            with_occurrence(particle) { leaf_fragment(:element, particle) }
          end
        end

        def compile_bounded_container(particle)
          with_occurrence(particle) do
            compile_particles(@container_particles.call(particle))
          end
        end

        # Choice branches run in parallel: one shared entry fans out to
        # every branch, every branch exit fans back in.
        def compile_choice_particles(particles)
          entry = next_state
          exit_state = next_state
          particles.each do |particle|
            p_entry, p_exit = compile_particle(particle)
            @epsilons[entry] << p_entry
            @epsilons[p_exit] << exit_state
          end
          [entry, exit_state]
        end

        def compile_group(particle)
          container = Array(@group_particles.call(particle)).first
          return empty_fragment unless container

          # §4.2.2 redefine bodies self-reference by name; the body and
          # the redefine target are distinct objects, so the compile
          # path set keys on the resolved container's identity — a
          # container may not compile within its own ancestry, while
          # sibling reuse still compiles fresh.
          @group_path ||= []
          return empty_fragment if @group_path.include?(container)

          @group_path.push(container)
          fragment = with_occurrence(particle) do
            compile_container_body(container)
          end
          @group_path.pop
          fragment
        end

        # A group ref expands to its declaration's container, whose own
        # kind (sequence vs choice vs all) decides the wiring. Imported
        # documents parse to the lutaml-model container classes —
        # groupO004's xs:all compiled ORDERED before both All classes
        # were wired to the bitmask.
        def compile_container_body(container)
          if container.is_a?(Lutaml::Xsd::Choice) ||
              container.is_a?(Lutaml::Xml::Schema::Xsd::Choice)
            compile_choice_particles(@container_particles.call(container))
          elsif container.is_a?(Lutaml::Xsd::All) ||
              container.is_a?(Lutaml::Xml::Schema::Xsd::All)
            with_occurrence(container) { compile_all(container) }
          else
            compile_particles(@container_particles.call(container))
          end
        end

        # xs:all members: any order, each 0..1 in XSD 1.0. Automaton
        # states are bitmasks of consumed members; a state is accepting
        # when every mandatory member is consumed. Members whose own
        # maximum exceeds one (XSD 1.1 permits bounded repeats, and a
        # wildcard with maxOccurs=unbounded is the absorbing slot —
        # wild073's skip-any takes every element the named particles
        # did not) loop on their post-consumption states.
        def flatten_all_members(members, depth = 0)
          return [] if depth > 8

          members.flat_map do |member|
            if member.is_a?(Lutaml::Xml::Schema::Xsd::Group) ||
                member.is_a?(Lutaml::Xsd::Group)
              containers = @group_particles.call(member)
              containers.flat_map do |container|
                if container.is_a?(Lutaml::Xsd::All) ||
                    container.is_a?(Lutaml::Xml::Schema::Xsd::All)
                  flatten_all_members(@container_particles.call(container),
                                      depth + 1)
                else
                  [container]
                end
              end
            else
              [member]
            end
          end
        end

        def compile_all(particle)
          members = flatten_all_members(@container_particles.call(particle))
          if members.size > MAX_ALL_MEMBERS
            entry, exit_state = compile_choice_particles(members)
            @epsilons[exit_state] << entry
            return [entry, exit_state]
          end
          mandatory = members.each_with_index.sum do |member, index|
            parse_occurs(member.min_occurs, 1).positive? ? (1 << index) : 0
          end
          states = Hash.new { |h, mask| h[mask] = next_state }
          members.each_with_index do |member, index|
            kind = if member.is_a?(Lutaml::Xsd::Any) ||
                member.is_a?(Lutaml::Xml::Schema::Xsd::Any)
                     :wildcard
                   else
                     :element
                   end
            (0...(1 << members.size)).each do |mask|
              next if mask[index] == 1

              transition = [kind, member, states[mask | (1 << index)]]
              transition_order(*transition)
              @transitions[states[mask]] << transition
            end
            next unless repeating_all_member?(member)

            (0...(1 << members.size)).each do |mask|
              state = states[mask | (1 << index)]
              @transitions[state] << [kind, member, state]
            end
          end
          entry = states[0]
          exit_state = next_state
          (0...(1 << members.size)).each do |mask|
            @epsilons[states[mask]] << exit_state if mask.allbits?(mandatory)
          end
          [entry, exit_state]
        end

        # Whether an all member may repeat inside one occurrence of the
        # all: a bounded repeat above one (XSD 1.1 §3.8.3 dropped the
        # 1.0 per-member maxOccurs=1 cap) or an unbounded member.
        #
        # @return [Boolean]
        def repeating_all_member?(member)
          maximum = parse_max_occurs(member.max_occurs, 1)
          maximum == UNBOUNDED || maximum > 1
        end

        def leaf_fragment(kind, particle)
          entry = next_state
          exit_state = next_state
          transition = [kind, particle, exit_state]
          transition_order(*transition)
          @transitions[entry] << transition
          [entry, exit_state]
        end

        def empty_fragment
          state = next_state
          [state, state]
        end

        # Wraps a body fragment with the particle's occurrence range:
        # min mandatory copies, then an unbounded loop on one extra copy
        # or (max - min) optional copies. The first body copy counts
        # toward the bound: with min=0 it IS the first optional copy, so
        # only max-1 more are wired (min=0/max=1 used to compile with
        # capacity 2 — masked for bare elements by the occurrence rule,
        # visible wherever nested group bounds lean on this verdict).
        def with_occurrence(particle)
          min = parse_occurs(particle.min_occurs, 1)
          max = parse_max_occurs(particle.max_occurs, 1)
          return empty_fragment if max.is_a?(Integer) && max.zero?

          entry, exit_state = yield
          cursor = exit_state
          last_entry = entry
          eff_min = [min, MAX_UNROLL].min
          (eff_min - 1).times do
            c_entry, c_exit = yield
            @epsilons[cursor] << c_entry
            cursor = c_exit
            last_entry = c_entry
          end
          final = next_state
          @epsilons[entry] << final if min.zero?
          if max == UNBOUNDED || min > MAX_UNROLL ||
              (max != UNBOUNDED && max - min > MAX_UNROLL)
            # Loop-or-finish from the LAST mandatory copy's exit only.
            # The first copy's exit must NOT shortcut to final — with
            # min >= 2 the ε-edge would bypass the mandatory copies and
            # accept after one consumption (particlesA013: any min=2
            # matched by a single child).
            @epsilons[cursor] << last_entry
            @epsilons[cursor] << final
          else
            @epsilons[cursor] << final
            optional = max - min - (min.zero? && max.is_a?(Integer) ? 1 : 0)
            optional.times do
              c_entry, c_exit = yield
              @epsilons[cursor] << c_entry
              @epsilons[c_exit] << final
              cursor = c_exit
            end
          end
          [entry, final]
        end

        def parse_occurs(value, default)
          return default if value.nil? || value.to_s.empty?

          value.to_i
        end

        def parse_max_occurs(value, default)
          return default if value.nil? || value.to_s.empty?
          return UNBOUNDED if value.to_s == "unbounded"

          value.to_i
        end
      end
    end
  end
end
