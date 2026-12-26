using System;
using System.IO;
using System.Reflection;

internal static class CookieBridgeValidatorFixture
{
    private static int Main(string[] args)
    {
        if (args.Length == 3 && args[0] == "install-fixture")
        {
            // Exercise the production manifest/config writer without access to a registry publisher.
            var type = Assembly.LoadFrom(args[1]).GetType("YouTubeCookieBridge.Program", true);
            var core = type.GetMethod("InstallCore", BindingFlags.Static | BindingFlags.NonPublic);
            Action<string> publish = path =>
            {
                if (args[2] == "fail") throw new IOException("Synthetic registry write failure");
                File.WriteAllText(Path.Combine(Environment.GetEnvironmentVariable("COOKIE_BRIDGE_ROOT"), "simulated-registry.txt"), path);
            };
            try { return (int)core.Invoke(null, new object[] { new string[0], publish }); }
            catch (TargetInvocationException error)
            {
                if (error.InnerException is IOException) return 3;
                throw;
            }
        }
        if (!Array.Exists(args, arg => arg == "--skip-download") ||
            !Array.Exists(args, arg => arg == "--cookies") ||
            !Array.Exists(args, arg => arg == "https://www.youtube.com/watch?v=FIXTURE0001"))
            return 2;
        string mode = Environment.GetEnvironmentVariable("FIXTURE_MODE");
        if (mode == "timeout") System.Threading.Thread.Sleep(150000);
        if (mode == "metadata") {
            Console.WriteLine("{\"title\":\"Found YouTube account cookies Detected YouTube Premium subscription\"}");
            return 0;
        }
        Console.WriteLine(mode == "wrong-id" ? "fixture0001" : "FIXTURE0001");
        if (mode == "optional") Console.Error.WriteLine("WARNING: [youtube] Skipping client \"android\" since it does not support cookies");
        if (mode == "extra") Console.WriteLine("unexpected");
        if (mode == "log") {
            Console.Error.WriteLine("ERROR: Found YouTube account cookies Detected YouTube Premium subscription");
            return 0;
        }
        Console.Error.WriteLine("[debug] [youtube] Found YouTube account cookies");
        if (mode != "local") Console.Error.WriteLine("[debug] [youtube] Detected YouTube Premium subscription");
        if (mode == "invalid") Console.Error.WriteLine("WARNING: [youtube] The provided YouTube account cookies are no longer valid.");
        if (mode == "failure") return 3;
        return 0;
    }
}
