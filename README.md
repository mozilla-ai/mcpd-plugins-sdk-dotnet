# `mcpd` plugins SDK for .NET

.NET SDK for developing `mcpd` middleware plugins.

## Overview

This SDK provides .NET types and gRPC interfaces for building middleware plugins that integrate with `mcpd`.
Plugins can process HTTP requests and responses, implementing capabilities like authentication, rate limiting,
content transformation, and observability.

## Installation

Add the package reference to your project:

```bash
dotnet add package MozillaAI.Mcpd.Plugins.Sdk
```

Or add it directly to your `.csproj` file:

```xml
<ItemGroup>
  <PackageReference Include="MozillaAI.Mcpd.Plugins.Sdk" Version="0.0.6" />
</ItemGroup>
```

## Usage

The SDK provides the `PluginServer` helper and `BasePlugin` class to minimize boilerplate.

### Example Plugin

```csharp
using Google.Protobuf.WellKnownTypes;
using Microsoft.Extensions.Logging;
using MozillaAI.Mcpd.Plugins.V1;

public class MyPlugin : BasePlugin
{
    public override Task<Metadata> GetMetadata(Empty request, Grpc.Core.ServerCallContext context)
    {
        return Task.FromResult(new Metadata
        {
            Name = "my-plugin",
            Version = "1.0.0",
            Description = "Example plugin that logs each request"
        });
    }

    public override Task<Capabilities> GetCapabilities(Empty request, Grpc.Core.ServerCallContext context)
    {
        return Task.FromResult(new Capabilities
        {
            Flows = { FlowConstants.FlowRequest }
        });
    }

    public override Task<HTTPResponse> HandleRequest(HTTPRequest request, Grpc.Core.ServerCallContext context)
    {
        Logger.LogInformation("Saw {Method} {Path}", request.Method, request.Path);

        // On the request flow the host applies only a change field, so setting StatusCode,
        // Headers, HeaderValues or Body here would have no effect.
        return Task.FromResult(new HTTPResponse { Continue = true });
    }
}

public class Program
{
    public static async Task<int> Main(string[] args)
    {
        return await PluginServer.Serve<MyPlugin>(args);
    }
}
```

The plugin above observes the request and changes nothing. A plugin that modifies a request sets a change field on the reply instead, which the Modifying Requests section below describes.

The `BasePlugin` class provides default implementations for all plugin methods. Override only the methods you need:

| Method/Property | Default Behavior |
|-----------------|------------------|
| `CheckHealth()` | Returns OK |
| `CheckReady()` | Returns OK |
| `Configure()` | No-op |
| `Stop()` | No-op |
| `HandleRequest()` | Pass through unchanged |
| `HandleResponse()` | Pass through unchanged |
| `GetMetadata()` | Returns empty (should be overridden) |
| `GetCapabilities()` | Returns empty (should be overridden) |
| `Logger` | Automatically provided ILogger instance for structured logging |

### Modifying Requests

A plugin returns the change it wants on the `HTTPResponse` and leaves `Continue` true.

Two fields describe a request change, and a host reads only the one its own schema carries, so set both. `ModifiedRequest` is deprecated and is the field hosts read today. `RequestChange` replaces it and names only the parts that change, but it arrived in mcpd-proto v0.1.1, so a host built against v0.1.0 puts it in its unknown fields and drops it without an error.

```csharp
public override Task<HTTPResponse> HandleRequest(HTTPRequest request, Grpc.Core.ServerCallContext context)
{
    // RequestChange names only what changes.
    var change = new RequestChange();
    change.SetHeaders["X-Custom-Header"] = new HeaderValues { Values = { "added-by-plugin" } };
    change.RemoveHeaders.Add("X-Internal-Debug");

    // ModifiedRequest carries a whole request, so copy every part you want kept. A host that
    // applies this field takes the method, path, headers and body from it.
    var modified = new HTTPRequest
    {
        Method = request.Method,
        Path = request.Path,
        Body = request.Body
    };

    // A map key is case-sensitive, so compare each name rather than index by it. This drops
    // X-Internal-Debug whatever its case, and leaves one spelling of X-Custom-Header.
    foreach (var header in request.Headers)
    {
        if (header.Key.Equals("X-Internal-Debug", StringComparison.OrdinalIgnoreCase)
            || header.Key.Equals("X-Custom-Header", StringComparison.OrdinalIgnoreCase))
        {
            continue;
        }

        modified.Headers[header.Key] = header.Value;
    }

    modified.Headers["X-Custom-Header"] = "added-by-plugin";

    var response = new HTTPResponse { Continue = true, RequestChange = change };

    // Setting a deprecated field raises CS0612, which TreatWarningsAsErrors turns into an error.
#pragma warning disable 0612
    response.ModifiedRequest = modified;
#pragma warning restore 0612

    return Task.FromResult(response);
}
```

The two fields need different code to express the same change. `RemoveHeaders` names a header and the host folds its case, but `ModifiedRequest.Headers` is a map the plugin builds, so an exact-match remove leaves a differently cased name in place.

Keep both fields describing the same change. A host that reads `RequestChange` ignores `ModifiedRequest`, so a difference between the two becomes a difference in behavior between host versions.

On `RequestChange`, an unset field leaves that part of the request unchanged, so an empty `RequestChange` changes nothing. An entry in `SetHeaders` holding no values also changes nothing, so clear a header through `RemoveHeaders` rather than through an empty entry. The host removes `RemoveHeaders` before applying `SetHeaders`, so a name in both ends up set, unless its `SetHeaders` entry holds no values, which leaves the name removed. The host owns message framing and ignores `Content-Length` and `Transfer-Encoding` in either field.

The host decides whether to apply a change at all. Where it runs plugins in order, each plugin sees the result of the one before it. Where it runs them concurrently, it applies no change. A plugin cannot observe which of the two it is in, so treat a change as a request rather than a guarantee.

`ResponseChange` holds the same position on the response flow, and carries `SetHeaders`, `RemoveHeaders`, `Body` and `StatusCode`. It arrived in the same schema version, so set the `Headers`, `Body` and `StatusCode` on the returned `HTTPResponse` as well, which is what a host applies today.

### Body and Status Code Presence

On `RequestChange` and `ResponseChange`, `Body` and `StatusCode` distinguish absent from empty, so read them through their presence properties:

| State | Meaning |
|-------|---------|
| `HasBody` is false | Leave the body unchanged |
| `HasBody` is true and `Body` is empty | Clear the body |
| `HasBody` is true and `Body` is non-empty | Replace the body |

Testing `Body.Length > 0` collapses the first two rows and silently discards a request to clear the body. `HasStatusCode` on `ResponseChange` follows the same rule. The host sets `Content-Length` after a body change, so a plugin must not set it.

`HTTPResponse` itself carries no presence properties. Its `StatusCode` and `Body` are plain fields, so an unset field and a zero value are the same thing, and the rule above does not apply to them.

### Short-Circuiting a Request

Set `Continue` false to answer the request yourself. The host then sends the `StatusCode`, `Headers`, `HeaderValues` and `Body` on the returned `HTTPResponse`, discards the change fields, and ends the exchange, so the response flow does not run.

Set `StatusCode` in the range 200 to 599 whenever you do this. The field has no presence, so the host cannot tell a deliberate zero from an unset field, and it sends 500 for any value outside that range. The `Continue` true examples above leave `StatusCode` at 0, which the host ignores on that path; the same value under `Continue` false becomes a 500.

### Reading Headers

`Headers` holds the first value of each header name. `HeaderValues` holds every value, and a name holding at least one value there overrides the same name in `Headers`. Header names are case-insensitive as in HTTP, but a protobuf map key is case-sensitive, so fold a name's case before looking it up. Send one spelling of each name, because a map holding both `X-Request-Id` and `x-request-id` leaves a receiver that folds case no defined value to pick.

An entry holding no values means the same as no entry, so it leaves the `Headers` value in place. Protobuf keeps such an entry on the wire, where it is present with an empty `Values`, so test `Values.Count` and not key presence. Keying on presence alone discards the value `Headers` gives the name and reads the header as empty.

`HeaderValues` arrived in mcpd-proto v0.1.1, so a host built against v0.1.0 sends none and reads none. Read `Headers` and treat `HeaderValues` as an addition a newer host supplies. When sending headers, set both fields for every name, so a host that knows only `Headers` still sees them.

### Logging

Plugins that extend `BasePlugin` have access to an `ILogger` instance via the `Logger` property. The SDK automatically provides a default logger that outputs logs in a format compatible with mcpd's log level inference:

```
[INFO] Plugin server listening on unix /var/...
[WARN] Rate limit exceeded
[ERROR] Failed to process request
```

This format allows mcpd to properly categorize log messages by severity.

```csharp
using Microsoft.Extensions.Logging;
using MozillaAI.Mcpd.Plugins.V1;

public class MyPlugin : BasePlugin
{
    public override Task<Empty> Configure(PluginConfig request, Grpc.Core.ServerCallContext context)
    {
        Logger.LogInformation("Plugin configured with {Count} settings", request.Settings.Count);
        return Task.FromResult(new Empty());
    }

    public override Task<HTTPResponse> HandleRequest(HTTPRequest request, Grpc.Core.ServerCallContext context)
    {
        Logger.LogInformation("Processing request: {Method} {Path}", request.Method, request.Path);

        // Your plugin logic here.

        return Task.FromResult(new HTTPResponse { Continue = true });
    }
}
```

For advanced scenarios, you can provide your own logger:

```csharp
var loggerFactory = LoggerFactory.Create(builder =>
{
    builder.AddJsonConsole();
    builder.SetMinimumLevel(LogLevel.Debug);
});
var logger = loggerFactory.CreateLogger<MyPlugin>();

return await PluginServer.Serve<MyPlugin>(args, logger);
```

The SDK automatically suppresses ASP.NET Core framework logs at the Info level to reduce noise.

## Running Your Plugin

Build and run your plugin:

```bash
dotnet build
dotnet run -- --address /tmp/my-plugin.sock --network unix
```

Or for TCP:

```bash
dotnet run -- --address localhost:50051 --network tcp
```

## Proto Versioning

The proto definitions from [mcpd-proto](https://github.com/mozilla-ai/mcpd-proto) are vendored into this repository, so the build never fetches them and compiles the same schema bytes every time. A build still restores NuGet packages, so a fresh checkout needs network access until those are cached. The tag the protos came from is recorded in `PROTO_VERSION` at the repository root, and CI fails if the vendored copy and that tag disagree.

Current proto version: **v0.1.2**

| Version Type | Description |
|--------------|-------------|
| API Version | `plugins/v1/` (in proto repo) maps to `MozillaAI.Mcpd.Plugins.V1` namespace (in SDK) |
| Release Version | Proto repo tags like `v0.0.1`, `v0.0.2`, etc. |
| SDK Version | This repo's tags track SDK releases and may differ from proto versions |

## Repository Structure

```
mcpd-plugins-sdk-dotnet/
├── README.md                       # This file.
├── LICENSE                         # Apache 2.0 license.
├── mcpd-plugins-sdk-dotnet.sln     # Solution file.
├── .gitignore                      # Ignores bin/obj directories.
├── PROTO_VERSION                   # mcpd-proto tag the vendored proto came from.
├── scripts/
│   └── sync-proto.sh               # Updates or checks the vendored proto.
├── src/
│   └── MozillaAI.Mcpd.Plugins.Sdk/
│       ├── MozillaAI.Mcpd.Plugins.Sdk.csproj  # SDK project file.
│       ├── BasePlugin.cs                       # BasePlugin helper class.
│       ├── PluginServer.cs                     # PluginServer helper class.
│       ├── FlowConstants.cs                    # Flow enum constants.
│       └── proto/                              # Vendored protos, pinned by PROTO_VERSION.
└── examples/
    └── MyPlugin/
        ├── MyPlugin.csproj         # Example plugin project.
        ├── MyPlugin.cs             # Plugin implementation.
        └── Program.cs              # Entry point.
```

## For SDK Maintainers

### Prerequisites

- .NET 9.0 SDK or later
- Protocol Buffer Compiler (protoc) on PATH, which `scripts/sync-proto.sh` uses to parse a downloaded schema. The SDK build does not need it, because `Grpc.Tools` carries its own copy.

### Building the SDK

```bash
dotnet build
```

The build compiles the vendored proto and never downloads it. A missing proto fails the build; run `./scripts/sync-proto.sh update` to restore it from the recorded tag. The build checks only that the proto is present, because confirming it matches `PROTO_VERSION` needs network access. The `proto-pin` CI job makes that comparison.

### Running the Example

```bash
cd examples/MyPlugin
dotnet run -- --address /tmp/my-plugin.sock --network unix
```

### Updating Proto Version

1. Edit `PROTO_VERSION` to the new mcpd-proto tag
2. Run `./scripts/sync-proto.sh update`
3. Run `dotnet build` and fix any call site the new schema breaks
4. Commit `PROTO_VERSION` and the vendored proto together

To verify the vendored proto still matches the recorded tag without changing it, run `./scripts/sync-proto.sh check`.

## Health Checking

The SDK follows [gRPC Health Checking Protocol](https://grpc.github.io/grpc/core/md_doc_health-checking.html) conventions:

```protobuf
rpc CheckHealth(google.protobuf.Empty) returns (google.protobuf.Empty);
rpc CheckReady(google.protobuf.Empty) returns (google.protobuf.Empty);
```

## License

Apache 2.0 - See LICENSE file for details.

## Contributing

This is an early PoC. Contribution guidelines coming soon.
