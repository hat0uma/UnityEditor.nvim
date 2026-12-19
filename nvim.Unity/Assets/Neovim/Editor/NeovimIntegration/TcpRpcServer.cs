using System;
using System.Collections.Concurrent;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using UnityEngine;

namespace NeovimEditor
{
    [Serializable]
    public struct RpcEnvelope
    {
        public string type, method, payload, error_message;
        public int id, error_code;
        public bool ok;

        public static RpcEnvelope Error(int id, int code, string message) => new RpcEnvelope
        {
            type = "response", id = id, error_code = code, error_message = message
        };

        public static RpcEnvelope Success(int id, string payload) => new RpcEnvelope
        {
            type = "response", id = id, ok = true, payload = payload
        };
    }

    internal sealed class TcpRpcServer : IDisposable
    {
        internal const int MaxPayload = 4 * 1024 * 1024;
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        private readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        private readonly CancellationTokenSource shutdown = new CancellationTokenSource();
        private readonly ConcurrentDictionary<Client, byte> clients = new ConcurrentDictionary<Client, byte>();
        private readonly DiscoveryFile discovery;
        private readonly Task accepting;
        private readonly string token;
        private long activity;
        public bool HasClients => clients.Any(pair => pair.Key.Authenticated);

        [Serializable]
        private struct Hello
        {
#pragma warning disable 0649
            public int protocol_version, client_pid;
            public string token, servername;
            public bool no_focus;
#pragma warning restore 0649
        }

        public TcpRpcServer()
        {
            var bytes = new byte[32];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            token = BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
            try
            {
                listener.Start();
                discovery = new DiscoveryFile(((IPEndPoint)listener.LocalEndpoint).Port, token);
                accepting = Task.Run(AcceptAsync);
            }
            catch
            {
                listener.Stop();
                discovery?.Dispose();
                throw;
            }
        }

        private bool TokenMatches(string value)
        {
            if (value == null || value.Length != token.Length) return false;
            int difference = 0;
            for (int i = 0; i < token.Length; i++) difference |= token[i] ^ value[i];
            return difference == 0;
        }

        private async Task AcceptAsync()
        {
            while (!shutdown.IsCancellationRequested)
            {
                try
                {
                    var socket = await listener.AcceptTcpClientAsync().ConfigureAwait(false);
                    if (clients.Count >= 16 || shutdown.IsCancellationRequested)
                    {
                        socket.Close();
                        continue;
                    }
                    var client = new Client(socket, this);
                    clients.TryAdd(client, 0);
                    if (shutdown.IsCancellationRequested) client.Close();
                    _ = client.RunAsync();
                }
                catch (Exception) when (shutdown.IsCancellationRequested) { return; }
                catch (SocketException) { await Task.Delay(100).ConfigureAwait(false); }
            }
        }

        // Unity APIs and all outgoing messages run on the editor thread.
        public void Update(Func<RpcEnvelope, RpcEnvelope> dispatch)
        {
            foreach (var pair in clients) pair.Key.Pump(dispatch);
        }

        public bool Notify(string method, string payload, bool latestOnly = false)
        {
            return Notify(method, payload, latestOnly, out _, out _);
        }

        public bool Notify(string method, string payload, bool latestOnly, out int targetClientPid, out bool focusOnOpen)
        {
            targetClientPid = 0;
            focusOnOpen = false;
            var message = new RpcEnvelope { type = "notification", method = method, payload = payload };
            bool sent = false;
            foreach (var client in clients.Keys.OrderByDescending(c => c.Activity))
            {
                if (!client.Authenticated || !client.Send(message)) continue;
                if (!sent)
                {
                    targetClientPid = client.ClientPid;
                    focusOnOpen = client.FocusOnOpen;
                }
                sent = true;
                if (latestOnly) break;
            }
            return sent;
        }

        public void Dispose()
        {
            shutdown.Cancel();
            listener.Stop();
            foreach (var client in clients.Keys) client.Close();
            discovery.Dispose();
            try { accepting.Wait(500); }
            catch (AggregateException) { }
        }

        private static async Task ReadExactly(NetworkStream stream, byte[] buffer)
        {
            int offset = 0;
            while (offset < buffer.Length)
            {
                int read = await stream.ReadAsync(buffer, offset, buffer.Length - offset).ConfigureAwait(false);
                if (read == 0) throw new EndOfStreamException();
                offset += read;
            }
        }

        private static async Task<RpcEnvelope> ReadAsync(NetworkStream stream)
        {
            var header = new byte[4];
            await ReadExactly(stream, header).ConfigureAwait(false);
            if (header[0] != 'U' || header[1] != 'N' || header[2] != 'V' || header[3] != 'M')
                throw new InvalidDataException();
            await ReadExactly(stream, header).ConfigureAwait(false);
            int size = header[0] | header[1] << 8 | header[2] << 16 | header[3] << 24;
            if (size <= 0 || size > MaxPayload) throw new InvalidDataException();
            var bytes = new byte[size];
            await ReadExactly(stream, bytes).ConfigureAwait(false);
            return JsonUtility.FromJson<RpcEnvelope>(Utf8.GetString(bytes));
        }

        private static byte[] Frame(RpcEnvelope message)
        {
            var json = JsonUtility.ToJson(message);
            int size = Utf8.GetByteCount(json);
            if (size > MaxPayload) throw new InvalidDataException("Response exceeds frame limit.");
            var frame = new byte[8 + size];
            frame[0] = (byte)'U';
            frame[1] = (byte)'N';
            frame[2] = (byte)'V';
            frame[3] = (byte)'M';
            for (int i = 0; i < 4; i++) frame[4 + i] = (byte)(size >> (8 * i));
            Utf8.GetBytes(json, 0, json.Length, frame, 8);
            return frame;
        }

        private sealed class Client
        {
            private readonly TcpClient socket;
            private readonly TcpRpcServer server;
            private readonly ConcurrentQueue<byte[]> outgoing = new ConcurrentQueue<byte[]>();
            private readonly SemaphoreSlim ready = new SemaphoreSlim(0);
            private readonly CancellationTokenSource closed = new CancellationTokenSource();
            private RpcEnvelope request;
            private TaskCompletionSource<bool> pending;
            private long lastActivity;
            public long Activity => Interlocked.Read(ref lastActivity);
            public bool Authenticated { get; private set; }
            public int ClientPid { get; private set; }
            public bool FocusOnOpen { get; private set; } = true;

            public Client(TcpClient socket, TcpRpcServer server)
            {
                this.socket = socket;
                this.server = server;
            }

            public void Close()
            {
                closed.Cancel();
                socket.Close();
                server.clients.TryRemove(this, out _);
            }

            private RpcEnvelope Authenticate(RpcEnvelope hello)
            {
                var denied = RpcEnvelope.Error(hello.id, -32001, "Unauthorized");
                if (hello.type != "request" || hello.method != "hello" || string.IsNullOrEmpty(hello.payload))
                    return denied;
                Hello data;
                try { data = JsonUtility.FromJson<Hello>(hello.payload); }
                catch (ArgumentException) { return denied; }
                if (!server.TokenMatches(data.token)) return denied;
                if (data.protocol_version != Version.ProtocolVersion)
                    return RpcEnvelope.Error(hello.id, -32002, "Protocol version mismatch");
                ClientPid = data.client_pid;
                FocusOnOpen = !data.no_focus;
                return default;
            }

            public async Task RunAsync()
            {
                try
                {
                    socket.NoDelay = true;
                    var stream = socket.GetStream();
                    using (var timeout = new Timer(_ => Close(), null, 3000, Timeout.Infinite))
                    {
                        request = await ReadAsync(stream).ConfigureAwait(false);
                        var error = Authenticate(request);
                        if (error.error_code != 0)
                        {
                            var frame = Frame(error);
                            await stream.WriteAsync(frame, 0, frame.Length).ConfigureAwait(false);
                            return;
                        }
                    }
                    _ = WriteAsync(stream);
                    while (!closed.IsCancellationRequested)
                    {
                        Interlocked.Exchange(ref lastActivity, Interlocked.Increment(ref server.activity));
                        // A single in-flight request per connection bounds input and preserves ordering.
                        var done = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                        using (closed.Token.Register(() => done.TrySetCanceled()))
                        {
                            Interlocked.Exchange(ref pending, done);
                            await done.Task.ConfigureAwait(false);
                        }
                        request = await ReadAsync(stream).ConfigureAwait(false);
                    }
                }
                catch (Exception e) when (e is IOException || e is SocketException || e is ArgumentException ||
                    e is OperationCanceledException || e is ObjectDisposedException || e is InvalidDataException) { }
                finally { Close(); }
            }

            public void Pump(Func<RpcEnvelope, RpcEnvelope> dispatch)
            {
                var done = Interlocked.Exchange(ref pending, null);
                if (done == null || closed.IsCancellationRequested) return;
                try
                {
                    var response = request.type != "request" || (Authenticated && request.method == "hello")
                        ? RpcEnvelope.Error(request.id, -32602, "Invalid request")
                        : dispatch(request);
                    if (Send(response) && !Authenticated)
                    {
                        if (response.ok) Authenticated = true;
                        else Close();
                    }
                }
                catch (Exception e)
                {
                    if (!Authenticated) Close();
                    else Send(RpcEnvelope.Error(request.id, -32000, e.Message));
                }
                finally { done.TrySetResult(true); }
            }

            public bool Send(RpcEnvelope message)
            {
                if (closed.IsCancellationRequested) return false;
                if (outgoing.Count >= 256)
                {
                    Close();
                    return false;
                }
                outgoing.Enqueue(Frame(message));
                ready.Release();
                return true;
            }

            private async Task WriteAsync(NetworkStream stream)
            {
                try
                {
                    while (true)
                    {
                        await ready.WaitAsync(closed.Token).ConfigureAwait(false);
                        if (outgoing.TryDequeue(out var frame))
                            await stream.WriteAsync(frame, 0, frame.Length).ConfigureAwait(false);
                    }
                }
                catch (Exception e) when (e is IOException || e is SocketException ||
                    e is OperationCanceledException || e is ObjectDisposedException) { }
                finally { Close(); }
            }
        }
    }
}
