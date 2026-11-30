using Xunit;
using Phos.Core;

namespace Phos.Tests;

public class SmokeTests
{
    [Fact]
    public void AppInfoMatchesPhos491()
    {
        Assert.Equal("Phos", PhosAppInfo.AppName);
        Assert.Equal("com.zeno.phos", PhosAppInfo.AppId);
        Assert.Equal("4.9.1", PhosAppInfo.Version);
    }
}
