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
            !Array.Exists(args, arg => arg == "fixture:offline"))
            return 2;
        Console.Error.WriteLine("[debug] Found YouTube account cookies");
        Console.Error.WriteLine("[debug] Detected YouTube Premium subscription");
        return 0;
    }
}
