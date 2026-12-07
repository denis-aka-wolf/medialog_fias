using System.Data;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.SqlClient;
using Microsoft.Win32.SafeHandles;

internal static class Program
{
    private static SqlConnection? _connection;
    private static SqlTransaction? _transaction;
    private static SafeAccessTokenHandle? _windowsToken;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    private static async Task<int> Main()
    {
        // stdout is a machine-readable JSON-lines protocol. Diagnostics go to stderr.
        while (await Console.In.ReadLineAsync() is { } line)
        {
            JsonElement request;
            string id = "";
            try
            {
                using var document = JsonDocument.Parse(line);
                request = document.RootElement;
                id = GetString(request, "id") ?? "";
                var method = GetString(request, "method")
                    ?? throw new InvalidOperationException("Request method is missing.");
                var args = request.TryGetProperty("args", out var value)
                    ? value
                    : default;
                var result = await DispatchAsync(method, args);
                WriteResponse(id, true, result, null);
                if (method == "shutdown") break;
            }
            catch (Exception error)
            {
                WriteResponse(id, false, null, DescribeError(error));
            }
        }

        await CloseAsync();
        return 0;
    }

    private static async Task<object?> DispatchAsync(string method, JsonElement args)
    {
        switch (method)
        {
            case "connect":
                await ConnectAsync(args);
                return new { connected = true };
            case "query":
                return await QueryAsync(args);
            case "execute":
                return await ExecuteAsync(args);
            case "beginTransaction":
                BeginTransaction();
                return new { transactionStarted = true };
            case "commit":
                await CommitAsync();
                return new { committed = true };
            case "rollback":
                await RollbackAsync();
                return new { rolledBack = true };
            case "close":
                await CloseAsync();
                return new { closed = true };
            case "shutdown":
                await CloseAsync();
                return new { stopped = true };
            default:
                throw new InvalidOperationException($"Unknown bridge method '{method}'.");
        }
    }

    private static async Task ConnectAsync(JsonElement args)
    {
        if (_connection is not null)
            throw new InvalidOperationException("A SQL Server connection is already open.");

        var host = RequiredString(args, "host");
        var database = RequiredString(args, "database");
        var port = args.TryGetProperty("port", out var portValue) && portValue.TryGetInt32(out var parsedPort)
            ? parsedPort
            : 1433;
        if (port is < 1 or > 65535)
            throw new ArgumentOutOfRangeException(nameof(port), "Port must be between 1 and 65535.");

        var authMode = GetString(args, "authMode") ?? "windowsCurrent";
        var builder = new SqlConnectionStringBuilder
        {
            DataSource = $"tcp:{host},{port}",
            InitialCatalog = database,
            ApplicationName = "Medialog FIAS",
            ConnectTimeout = 15,
            PersistSecurityInfo = false,

            // Diagnostic compatibility test: keep encryption optional, but bypass
            // certificate-chain validation to distinguish certificate trust failures
            // from TLS protocol/cipher negotiation failures. Do not treat this as the
            // final production security policy.
            Encrypt = false,
            TrustServerCertificate = true
        };

        if (authMode == "sqlServer")
        {
            builder.IntegratedSecurity = false;
            builder.UserID = RequiredString(args, "username");
            builder.Password = RequiredString(args, "password");
        }
        else if (authMode is "windowsCurrent" or "windowsOther")
        {
            builder.IntegratedSecurity = true;
        }
        else
        {
            throw new InvalidOperationException($"Unsupported authentication mode '{authMode}'.");
        }

        var connection = new SqlConnection(builder.ConnectionString);
        try
        {
            if (authMode == "windowsOther")
            {
                var username = RequiredString(args, "windowsUsername");
                var password = RequiredString(args, "windowsPassword");
                var (user, domain) = SplitWindowsAccount(username);
                if (!OperatingSystem.IsWindows())
                    throw new PlatformNotSupportedException("Windows account impersonation is available only on Windows.");

                // NEW_CREDENTIALS uses the supplied identity for outbound network authentication
                // without requiring that account to have local interactive logon rights. 
                if (!LogonUser(user, domain, password, 9, 3, out var token))
                    throw new InvalidOperationException(
                        $"Windows sign-in failed (Win32 error {Marshal.GetLastWin32Error()}). " +
                        "Check the account name, password and logon rights.");

                _windowsToken = token;
                WindowsIdentity.RunImpersonated(token, connection.Open);
            }
            else
            {
                await connection.OpenAsync();
            }

            _connection = connection;
        }
        catch
        {
            await connection.DisposeAsync();
            _windowsToken?.Dispose();
            _windowsToken = null;
            throw;
        }
    }

    private static async Task<object> QueryAsync(JsonElement args)
    {
        var connection = RequireConnection();
        await using var command = CreateCommand(connection, args);
        await using var reader = await command.ExecuteReaderAsync();
        var rows = new List<Dictionary<string, object?>>();
        while (await reader.ReadAsync())
        {
            var row = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
            for (var index = 0; index < reader.FieldCount; index++)
                row[reader.GetName(index)] = ConvertValue(reader.GetValue(index));
            rows.Add(row);
        }
        return rows;
    }

    private static async Task<object> ExecuteAsync(JsonElement args)
    {
        var connection = RequireConnection();
        await using var command = CreateCommand(connection, args);
        var affected = await command.ExecuteNonQueryAsync();
        return new { rowsAffected = affected };
    }

    private static SqlCommand CreateCommand(SqlConnection connection, JsonElement args)
    {
        var sql = RequiredString(args, "sql");
        var command = connection.CreateCommand();
        command.CommandText = sql;
        command.CommandTimeout = 120;
        command.Transaction = _transaction;

        if (args.TryGetProperty("parameters", out var parameters) &&
            parameters.ValueKind == JsonValueKind.Object)
        {
            foreach (var property in parameters.EnumerateObject())
            {
                var parameterName = property.Name.StartsWith('@')
                    ? property.Name
                    : "@" + property.Name;
                if (property.Value.ValueKind == JsonValueKind.Object &&
                    property.Value.TryGetProperty("$sqlType", out var typeValue))
                {
                    var type = typeValue.GetString();
                    var value = property.Value.TryGetProperty("value", out var raw)
                        ? ConvertParameter(raw)
                        : DBNull.Value;
                    var parameter = new SqlParameter(parameterName, value);
                    if (property.Value.TryGetProperty("size", out var sizeValue) &&
                        sizeValue.TryGetInt32(out var size))
                        parameter.Size = size;
                    parameter.SqlDbType = type switch
                    {
                        "varchar" => SqlDbType.VarChar,
                        "nvarchar" => SqlDbType.NVarChar,
                        "int" => SqlDbType.Int,
                        "bigint" => SqlDbType.BigInt,
                        "bit" => SqlDbType.Bit,
                        "uniqueidentifier" => SqlDbType.UniqueIdentifier,
                        _ => throw new InvalidOperationException($"Unsupported SQL parameter type '{type}'.")
                    };
                    command.Parameters.Add(parameter);
                }
                else
                {
                    command.Parameters.AddWithValue(parameterName, ConvertParameter(property.Value));
                }
            }
        }

        return command;
    }

    private static object ConvertParameter(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.Null or JsonValueKind.Undefined => DBNull.Value,
        JsonValueKind.String => value.GetString()!,
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Number when value.TryGetInt32(out var intValue) => intValue,
        JsonValueKind.Number when value.TryGetInt64(out var longValue) => longValue,
        JsonValueKind.Number => value.GetDecimal(),
        JsonValueKind.Object => value.GetRawText(),
        JsonValueKind.Array => value.GetRawText(),
        _ => DBNull.Value
    };

    private static object? ConvertValue(object value)
    {
        if (value is DBNull) return null;
        if (value is byte[] bytes) return Convert.ToBase64String(bytes);
        if (value is DateTime dateTime) return dateTime.ToString("O");
        if (value is DateTimeOffset dateTimeOffset) return dateTimeOffset.ToString("O");
        if (value is TimeSpan timeSpan) return timeSpan.ToString();
        if (value is Guid guid) return guid.ToString();
        if (value is System.Data.SqlTypes.INullable nullable)
            return nullable.IsNull ? null : ConvertValue(nullable.ToString() ?? "");
        return value;
    }

    private static void BeginTransaction()
    {
        if (_transaction is not null)
            throw new InvalidOperationException("A transaction is already active.");
        _transaction = RequireConnection().BeginTransaction();
    }

    private static async Task CommitAsync()
    {
        var transaction = _transaction
            ?? throw new InvalidOperationException("There is no active transaction.");
        _transaction = null;
        await transaction.CommitAsync();
        await transaction.DisposeAsync();
    }

    private static async Task RollbackAsync()
    {
        var transaction = _transaction;
        if (transaction is null) return;
        _transaction = null;
        try { await transaction.RollbackAsync(); }
        finally { await transaction.DisposeAsync(); }
    }

    private static async Task CloseAsync()
    {
        if (_transaction is not null)
        {
            try { await RollbackAsync(); }
            catch (Exception error) { Console.Error.WriteLine(error); }
        }
        var connection = _connection;
        _connection = null;
        if (connection is not null)
            await connection.DisposeAsync();
        _windowsToken?.Dispose();
        _windowsToken = null;
    }

    private static SqlConnection RequireConnection() =>
        _connection ?? throw new InvalidOperationException("SQL Server is not connected.");

    private static (string User, string? Domain) SplitWindowsAccount(string account)
    {
        var separator = account.IndexOf('\\');
        if (separator > 0)
            return (account[(separator + 1)..], account[..separator]);
        return (account, null);
    }

    private static string RequiredString(JsonElement args, string name) =>
        GetString(args, name) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Required field '{name}' is missing.");

    private static string? GetString(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object &&
        element.TryGetProperty(name, out var value) &&
        value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    private static string DescribeError(Exception error)
    {
        var details = new List<string>();

        if (error is SqlException sql)
        {
            details.Add(
                $"SQL Server error {sql.Number}, state {sql.State}, class {sql.Class}: {sql.Message}");
            details.Add($"Client connection ID: {sql.ClientConnectionId}");

            foreach (SqlError item in sql.Errors)
            {
                details.Add(
                    $"SQL error detail: number={item.Number}, state={item.State}, " +
                    $"class={item.Class}, server='{item.Server}', procedure='{item.Procedure}', " +
                    $"line={item.LineNumber}: {item.Message}");
            }
        }
        else
        {
            details.Add($"{error.GetType().FullName}: {error.Message}");
        }

        // SqlClient often stores the useful TLS/socket failure in InnerException.
        // Include the complete chain because the outer SqlException can hide its cause.
        for (var inner = error.InnerException; inner is not null; inner = inner.InnerException)
        {
            details.Add($"Inner exception ({inner.GetType().FullName}, HResult=0x{inner.HResult:X8}): " +
                inner.Message);
        }

        return string.Join(Environment.NewLine, details);
    }

    private static void WriteResponse(string id, bool ok, object? result, string? error)
    {
        var response = new { id, ok, result, error };
        Console.Out.WriteLine(JsonSerializer.Serialize(response, JsonOptions));
        Console.Out.Flush();
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool LogonUser(
        string username,
        string? domain,
        string password,
        int logonType,
        int logonProvider,
        out SafeAccessTokenHandle token);
}
