using NUnit.Framework;
using UnityEditor;
using UnityEngine;

public class FumenShaderTests
{
    [Test]
    public void ShaderCompilesWithFourPasses()
    {
        var shader = Shader.Find("Hidden/Fumen/SSGI");
        Assert.IsNotNull(shader, "Hidden/Fumen/SSGI not found");
        Assert.IsFalse(ShaderUtil.ShaderHasError(shader), "Fumen shader has compile errors");
        Assert.AreEqual(4, shader.passCount, "Pass count must match FumenPass.Pass enum");
    }

    [Test]
    public void VoxelComputeCompilesWithKernels()
    {
        var guids = AssetDatabase.FindAssets("FumenVoxels t:ComputeShader");
        Assert.IsNotEmpty(guids, "FumenVoxels.compute not found");
        var cs = AssetDatabase.LoadAssetAtPath<ComputeShader>(AssetDatabase.GUIDToAssetPath(guids[0]));
        foreach (var msg in ShaderUtil.GetComputeShaderMessages(cs))
            Assert.AreNotEqual(UnityEditor.Rendering.ShaderCompilerMessageSeverity.Error, msg.severity, msg.message);
        Assert.IsTrue(cs.HasKernel("Update"));
        Assert.IsTrue(cs.HasKernel("Inject"));
        Assert.IsTrue(cs.HasKernel("GeometryClear"));
        Assert.IsTrue(cs.HasKernel("Voxelize"));
        Assert.IsTrue(cs.HasKernel("Light"));
    }
}
