namespace Unify;

/// The files built into the app.
public static class Assets
{
    public static Stream Open(string name) => typeof(Assets).Assembly.GetManifestResourceStream("Unify.Assets." + name)
        ?? throw new FileNotFoundException("The app is missing " + name);

    public static string Text(string name)
    {
        using var reader = new StreamReader(Open(name));
        return reader.ReadToEnd();
    }
}
