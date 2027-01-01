# Project Architecture & Philosophy

This document outlines the architectural design and project structure of the AI Consumption Tracker.

## Core Philosophy: Clean Architecture

The project follows the principles of **Clean Architecture** to maintain a separation of concerns, improve testability, and ensure platform independence where possible.

## Platform Baseline: .NET 10

The solution baseline is **.NET 10**, pinned by `global.json` (SDK `10.0.300`, roll-forward `latestFeature`).

- Application projects target `net10.0`; the Windows projects (`Monitor.Tests`, `Tests`, `UI.Slim`, `Web.Tests`) target `net10.0-windows10.0.17763.0`.
- Dependency upgrades should prefer the latest versions that work cleanly with this baseline.
- Test and tooling packages must not silently force the project toward a different runtime than the application itself.
- Web-test host packages (for example `Microsoft.AspNetCore.Mvc.Testing`) stay aligned with the application runtime unless there is an explicit decision to modernize the web test harness separately.

This rule exists to reduce accidental breakage from version skew between the runtime, hosting stack, and test infrastructure.

### 1. Separation of Intent from Implementation
We separate **What** the application does (Core) from **How** it does it (Infrastructure).
- Interfaces are defined in **Core**.
- Concrete implementations (Database, API Clients, Windows Services) are in **Infrastructure**.

### 2. Dependency Rule
Dependencies always point inwards.
- `UI.Slim`, `Monitor`, `Web`, and `CLI` depend on `Infrastructure` and `Core`.
- `Infrastructure` depends on `Core`.
- `Core` has **zero** dependencies on other project layers.

---

## Project Structure

### [AIUsageTracker.Core](../AIUsageTracker.Core/)
The **Domain Layer**. It contains:
- **Models**: Plain Data Objects (DTOs) used across the entire solution (for example `ProviderUsage`).
- **Interfaces**: Definitions for services (for example `INotificationService`, `IProviderService`).
- **Shared Logic**: Utility classes that are platform-agnostic.
- **Philosophy**: This project should remain "pure" .NET without any Windows-specific or third-party library dependencies (except for basic logging or JSON).

### [AIUsageTracker.Infrastructure](../AIUsageTracker.Infrastructure/)
The **Implementation Layer**. It contains:
- **Providers**: The actual logic for connecting to AI Service APIs (OpenAI, Anthropic, etc.).
- **Data Access**: SQLite implementation using Dapper for usage history.
- **Services**: Concrete implementations of Core interfaces (for example `WindowsNotificationService`).
- **Configuration**: Logic for loading/saving `auth.json` and `providers.json`.

### [AIUsageTracker.Monitor](../AIUsageTracker.Monitor/)
The **Background Engine**.
- It runs as a low-privilege background process.
- It is responsible for periodic data collection from all AI providers.
- It exposes a **Local REST API** (typically on port 5000) that the UI and CLI consume.
- **Philosophy**: Centrally manage data collection to prevent multiple applications from hitting API rate limits simultaneously.

### [AIUsageTracker.UI.Slim](../AIUsageTracker.UI.Slim/)
The **Presentation Layer**.
- A lightweight tray-based monitor for quick status checks, with the management dashboard.
- It communicates with the **Monitor** via the local API.

### [AIUsageTracker.CLI](../AIUsageTracker.CLI/)
The **Management Tool**.
- Provides a command-line interface `act` for users who prefer the terminal.
- Allows for scripting and headless status checks.

### [AIUsageTracker.Web](../AIUsageTracker.Web/)
The **Alternative Dashboard**.
- A web-based view of the usage data, useful for remote monitoring or as a lightweight alternative to the WPF apps.

---

## Why This Matters

1. **Robustness**: If the UI crashes, the Monitor continues to track data.
2. **Performance**: The UI stays responsive because heavy network/DB work is offloaded to the Monitor.
3. **Flexibility**: You can use the CLI, the Slim UI, or the Web dashboard interchangeably—they all talk to the same source of truth (the Monitor).
4. **Maintainability**: Adding a new AI provider only requires a new class in `Infrastructure`, without touching the UI logic.
