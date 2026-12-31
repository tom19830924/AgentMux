import Foundation

/// Generates a zsh completion script for `am` (or an alias binary such as `am-dev`).
enum ZshCompletion {
    private static let subcommands: [(name: String, description: String)] = [
        ("init", "Create .agentmux/ and set up the first gateway"),
        ("add", "Add a gateway, or another agent to one you have"),
        ("edit", "Change a gateway's base URL or key"),
        ("delete", "Remove an agent or delete a gateway, keeping stored keys"),
        ("key", "List, update, or remove stored API keys"),
        ("ls", "List this project's gateways"),
        ("doctor", "Check local CLIs, project config, key safety, and add-ons"),
        ("statusline", "Write the built-in status line script to .agentmux/<agent>/"),
        ("global-rules", "Link the agent's user global rules file into .agentmux/<agent>/"),
    ]

    static func gatewayEntries(from config: GatewayFile) -> String {
        let lines = config.gateways.compactMap { gateway -> String? in
            let id = sanitizeSingleLine(gateway.id)
            guard !id.isEmpty else { return nil }

            let agents = gateway.bindings.keys.sorted().joined(separator: ", ")
            let label = gateway.label
                .map(sanitizeSingleLine)
                .flatMap { $0.isEmpty || $0 == id ? nil : $0 }

            let description: String
            switch (label, agents.isEmpty) {
            case let (label?, false):
                description = "\(label) (\(agents))"
            case let (label?, true):
                description = label
            case (nil, false):
                description = agents
            case (nil, true):
                description = ""
            }
            return description.isEmpty ? id : "\(id)\t\(description)"
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    static func script(for rawCommandName: String) -> String {
        let command = sanitizeCommandName(rawCommandName)
        let functionName = "_\(command)"
        let gatewaysFunctionName = "_\(command)_gateways"
        let subcommandEntries = subcommands
            .map { "    '\($0.name):\(escapeSingleQuote($0.description))'" }
            .joined(separator: "\n")
        let agentEntries = Agent.allCases
            .map { "    '\($0.id):\(escapeSingleQuote($0.displayName))'" }
            .joined(separator: "\n")
        let agentPattern = Agent.allCases.map(\.id).joined(separator: "|")

        return """
        #compdef \(command)

        \(gatewaysFunctionName)() {
          local cmd="\(command)"
          if [[ -n "${words[1]}" ]] && { (( $+commands[${words[1]}] )) || [[ -f "${words[1]}" && -x "${words[1]}" ]]; }; then
            cmd="${words[1]}"
          fi

          local output
          output="$(command "$cmd" completion gateways 2>/dev/null)" || output=""

          local -a gateways
          local line id desc
          if [[ -n "$output" ]]; then
            for line in "${(@f)output}"; do
              [[ -z "$line" ]] && continue
              if [[ "$line" == *$'\\t'* ]]; then
                id="${line%%$'\\t'*}"
                desc="${line#*$'\\t'}"
              else
                id="$line"
                desc=""
              fi
              id="${id//\\\\/\\\\\\\\}"
              id="${id//:/\\\\:}"
              if [[ -n "$desc" ]]; then
                gateways+=("${id}:${desc}")
              else
                gateways+=("${id}")
              fi
            done
          fi

          if (( ${#gateways} > 0 )); then
            _describe -t gateways 'gateway' gateways
          else
            _message 'gateway id'
          fi
        }

        \(functionName)() {
          local -a subcommands agents run_options top_options
          subcommands=(
        \(subcommandEntries)
          )
          agents=(
        \(agentEntries)
          )
          run_options=(
            '-g:Skip the menu and use this gateway'
            '--gateway:Skip the menu and use this gateway'
            '--dry-run:Print what would be injected, without starting anything'
          )
          top_options=(
            '-h:Show help'
            '--help:Show help'
            '-v:Show version'
            '--version:Show version'
          )

          if (( CURRENT == 2 )); then
            if [[ "${words[CURRENT]}" == --gateway=* ]]; then
              compset -P '--gateway='
              \(gatewaysFunctionName)
            elif [[ "${words[CURRENT]}" == -* ]]; then
              _describe -t options 'option' run_options
              _describe -t options 'option' top_options
            else
              _describe -t commands 'command' subcommands
              _describe -t agents 'agent' agents
            fi
            return
          fi

          case "${words[2]}" in
            statusline|global-rules)
              if (( CURRENT == 3 )); then
                _describe -t agents 'agent' agents
              fi
              return
              ;;
            key)
              if (( CURRENT == 3 )); then
                local -a key_subcommands
                key_subcommands=(
                  'ls:List stored and referenced API keys'
                  'set:Update a stored API key'
                  'rm:Remove an unused stored API key'
                )
                _describe -t commands 'key subcommand' key_subcommands
              fi
              return
              ;;
            init|add|edit|delete|ls|doctor|-h|--help|-v|--version)
              return
              ;;
          esac

          # Launch form: `\(command) [options] <agent> [passthrough...]`
          local i=2
          local expect_gateway=0
          while (( i < CURRENT )); do
            if (( expect_gateway )); then
              expect_gateway=0
              (( i++ ))
              continue
            fi
            case "${words[i]}" in
              -g|--gateway)
                expect_gateway=1
                ;;
              \(agentPattern))
                _default
                return
                ;;
            esac
            (( i++ ))
          done

          if (( expect_gateway )); then
            \(gatewaysFunctionName)
            return
          fi

          if [[ "${words[CURRENT]}" == --gateway=* ]]; then
            compset -P '--gateway='
            \(gatewaysFunctionName)
            return
          fi

          if [[ "${words[CURRENT]}" == -* ]]; then
            _describe -t options 'option' run_options
          else
            _describe -t agents 'agent' agents
          fi
        }

        if [[ "$funcstack[1]" == "\(functionName)" ]]; then
          \(functionName) "$@"
        else
          compdef \(functionName) \(command)
        fi
        """
            + "\n"
    }

    private static func sanitizeSingleLine(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func sanitizeCommandName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let allowed = base.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return allowed.isEmpty ? "am" : allowed
    }

    private static func escapeSingleQuote(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }
}
