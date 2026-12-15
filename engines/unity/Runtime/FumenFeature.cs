using UnityEngine;
using UnityEngine.Rendering;
using UnityEngine.Rendering.Universal;

namespace Fumen
{
    /// <summary>Add to a URP Renderer asset to enable Fumen screen-space GI.</summary>
    public class FumenFeature : ScriptableRendererFeature
    {
        [System.Serializable]
        public class Settings
        {
            public RenderPassEvent injectionPoint = RenderPassEvent.BeforeRenderingTransparents;
            [Min(0)] public float intensity = 1f;
            [Range(0, 1)] public float aoStrength = 0.3f;
            [Range(1, 8)] public int raysPerPixel = 2;
            [Range(4, 64)] public int steps = 16;
            [Tooltip("World-space ray length.")]
            [Min(0.01f)] public float maxDistance = 3f;
            [Tooltip("World-space depth a ray may pass behind a surface and still count as a hit.")]
            [Min(0.001f)] public float thickness = 0.3f;
            public bool halfResolution = true;
            [Tooltip("Weight of the new frame. Lower = smoother, more ghosting.")]
            [Range(0.01f, 1)] public float temporalBlend = 0.1f;
            [Tooltip("Denoise radius in trace pixels. 0 disables.")]
            [Range(0, 4)] public float denoiseRadius = 1.5f;

            [Header("World-space fallback")]
            [Tooltip("When a screen ray misses, march a camera-centered voxel radiance cache instead.")]
            public bool worldFallback = true;
            [Tooltip("Voxels per axis per cascade. Fumen keeps fine and 4x-coarser caches.")]
            [Range(16, 128)] public int voxelResolution = 64;
            [Min(0.01f)] public float voxelSize = 0.25f;
            [Range(4, 128)] public int worldSteps = 48;
            [Tooltip("Per-frame retention of cached voxels. Lower forgets moved objects faster.")]
            [Range(0.5f, 1)] public float voxelDecay = 0.97f;

            [Header("Mesh voxelization")]
            [Tooltip("Voxelize scene meshes so geometry the camera never saw still bounces light. Meshes need Read/Write enabled.")]
            public bool meshVoxelization = true;
            public LayerMask voxelizeLayers = ~0;
            [Range(1000, 4000000)] public int maxTriangles = 500000;
            [Tooltip("Sun shadow march steps per voxel, one voxel each. 0 = unshadowed.")]
            [Range(0, 64)] public int shadowSteps = 16;
        }

        /// <summary>Call after spawning or removing renderers at runtime so mesh voxelization picks them up.</summary>
        public static void MarkGeometryDirty() => FumenSceneGeometry.MarkAllDirty();

        public Settings settings = new Settings();

        // Serialized so builds include the shaders once the feature has been viewed in the editor.
        [SerializeField] Shader shader;
        [SerializeField] ComputeShader voxelShader;

        Material material;
        FumenPass pass;

        public override void Create()
        {
            Release();
            if (shader == null) shader = Shader.Find("Hidden/Fumen/SSGI");
            if (shader == null)
            {
                Debug.LogWarning("Fumen: shader 'Hidden/Fumen/SSGI' not found.");
                return;
            }
#if UNITY_EDITOR
            if (voxelShader == null)
            {
                var guids = UnityEditor.AssetDatabase.FindAssets("FumenVoxels t:ComputeShader");
                if (guids.Length > 0)
                {
                    voxelShader = UnityEditor.AssetDatabase.LoadAssetAtPath<ComputeShader>(UnityEditor.AssetDatabase.GUIDToAssetPath(guids[0]));
                    UnityEditor.EditorUtility.SetDirty(this);
                }
            }
#endif
            material = CoreUtils.CreateEngineMaterial(shader);
            // No compute support or missing shader: the world fallback stays off, screen tracing still runs.
            pass = new FumenPass(material, SystemInfo.supportsComputeShaders ? voxelShader : null, settings);
        }

        public override void AddRenderPasses(ScriptableRenderer renderer, ref RenderingData renderingData)
        {
            if (pass == null) return;
            pass.renderPassEvent = settings.injectionPoint;
            pass.ConfigureInput(ScriptableRenderPassInput.Depth | ScriptableRenderPassInput.Normal | ScriptableRenderPassInput.Motion);
            renderer.EnqueuePass(pass);
        }

        protected override void Dispose(bool disposing) => Release();

        void Release()
        {
            pass?.Dispose();
            pass = null;
            CoreUtils.Destroy(material);
            material = null;
        }
    }
}
