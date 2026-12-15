using System.IO;
using UnrealBuildTool;

public class Fumen : ModuleRules
{
	public Fumen(ReadOnlyTargetRules Target) : base(Target)
	{
		PCHUsage = PCHUsageMode.UseExplicitOrSharedPCHs;
		PrivateDependencyModuleNames.AddRange(new[]
		{
			"Core", "CoreUObject", "Engine", "Projects", "RenderCore", "Renderer", "RHI"
		});
		// FViewInfo and FPostProcessingInputs are renderer-internal.
		string RendererDir = GetModuleDirectory("Renderer");
		PrivateIncludePaths.Add(Path.Combine(RendererDir, "Private"));
		PrivateIncludePaths.Add(Path.Combine(RendererDir, "Internal"));
	}
}
