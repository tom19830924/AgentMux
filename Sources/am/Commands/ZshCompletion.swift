import Foundation

/// Generates a zsh completion script for `am` (or an alias binary such as `am-dev`).
enum ZshCompletion {
    private static let subcommands: [(name: String, description: String)] = [
        ("init", "Create .agentmux/ and set up the first gateway"),
        ("add", "Add a gateway, or another agent to one you have"),
        ("edit", "Change a gateway's base URL or key"),
        ("delete", "Remove an agent or delete a gateway, keeping stored keys"),
        ("key", "Update a stored API key"),
        ("ls", "List this project's gateways"),
        ("doctor", "Check local CLIs, project config, key safety, and add-ons"),
        ("statusline", "Write the built-in status line script to .agentmux/<agent>/"),
        ("global-rules", "Link the agent's user global rules file into .agentmux/<agent>/"),
    ]

    static func script(for rawCommandName: String) -> String {
        let command = sanitizeCommandName(rawCommandName)
        let functionName = "_\(command)"
        let subcommandEntries = subcommands
            .map { "    '\($0.name):\(escapeSingleQuote($0.description))'" }
            .joined(separator: "\n")
        let agentEntries = Agent.allCases
            .map { "    '\($0.id):\(escapeSingleQuote($0.displayName))'" }
            .joined(separator: "\n")
        let agentPattern = Agent.allCases.map(\.id).joined(separator: "|")

        return """
        #compdef \(command)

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
            if [[ "${words[CURRENT]}" == -* ]]; then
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
                key_subcommands=('set:Update a stored API key')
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
            _message 'gateway id'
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

    private static func sanitizeCommandName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let allowed = base.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return allowed.isEmpty ? "am" : allowed
    }

    private static func escapeSingleQuote(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }
}
