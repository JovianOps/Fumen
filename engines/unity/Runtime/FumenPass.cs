using System.Collections.Generic;
using UnityEngine;
using UnityEngine.Experimental.Rendering;
using UnityEngine.Rendering;
using UnityEngine.Rendering.RenderGraphModule;
using UnityEngine.Rendering.Universal;

namespace Fumen
{
    /// <summary>
    /// Voxels (update, voxelize meshes, inject screen, light) -> Trace (screen, then voxel fallback) -> Temporal (writes history)
    /// -> Denoise -> Composite (becomes camera color).
    /// RenderGraph only (Unity 6+). Compatibility mode is not supported.
    /// </summary>
    class FumenPass : ScriptableRenderPass, System.IDisposable
    {
        // Must match pass order in Fumen.shader.
        enum Pass { Trace = 0, Temporal = 1, Denoise = 2, Composite = 3 }
        const int VoxelCascadeCount = 2;

        class History
        {
            public RTHandle read, write;
            public readonly RTHandle[] voxels = new RTHandle[VoxelCascadeCount];
            public readonly RTHandle[] geometry = new RTHandle[VoxelCascadeCount];
            public readonly RTHandle[] geometryNormal = new RTHandle[VoxelCascadeCount];
            public readonly Vector3Int[] voxelOrigin = new Vector3Int[VoxelCascadeCount];
            public readonly float[] voxelSize = new float[VoxelCascadeCount];
            public void Release()
            {
                read?.Release(); write?.Release();
                for (int i = 0; i < VoxelCascadeCount; i++)
                {
                    voxels[i]?.Release(); geometry[i]?.Release(); geometryNormal[i]?.Release();
                }
            }
        }

        class PassData
        {
            public Material material;
            public int pass;
            public MaterialPropertyBlock props;
            public readonly List<(int id, TextureHandle tex)> textures = new();
        }

        class VoxelPassData
        {
            public ComputeShader cs;
            public int updateKernel, injectKernel, resolution, injectW, injectH;
            public int clearKernel, voxelizeKernel, lightKernel, triangleCount; // triangleCount 0 = no mesh voxelization
            public GraphicsBuffer triangles, instances;
            public Vector4 sunDir, sunColor, ambient;
            public TextureHandle[] voxels, geometry, geometryNormal;
            public TextureHandle depth, color;
            public int[][] origin, prevOrigin;
            public Vector4[] voxelParams;
            public Vector4 texel;
            public Matrix4x4 invVP;
        }

        static readonly int ColorId = Shader.PropertyToID("_FumenColor");
        static readonly int DepthId = Shader.PropertyToID("_CameraDepthTexture");
        static readonly int NormalsId = Shader.PropertyToID("_CameraNormalsTexture");
        static readonly int MotionId = Shader.PropertyToID("_FumenMotion");
        static readonly int TraceId = Shader.PropertyToID("_FumenTrace");
        static readonly int HistoryId = Shader.PropertyToID("_FumenHistory");
        static readonly int GIId = Shader.PropertyToID("_FumenGI");
        static readonly int VoxelsId = Shader.PropertyToID("_FumenVoxels");
        static readonly int VoxelsCoarseId = Shader.PropertyToID("_FumenVoxelsCoarse");
        static readonly int VPId = Shader.PropertyToID("_FumenVP");
        static readonly int InvVPId = Shader.PropertyToID("_FumenInvVP");
        static readonly int ViewId = Shader.PropertyToID("_FumenView");
        static readonly int ParamsId = Shader.PropertyToID("_FumenParams");
        static readonly int Params2Id = Shader.PropertyToID("_FumenParams2");
        static readonly int TexelId = Shader.PropertyToID("_FumenTexel");
        static readonly int FrameId = Shader.PropertyToID("_FumenFrame");
        static readonly int HistoryValidId = Shader.PropertyToID("_FumenHistoryValid");
        static readonly int VoxelParamsId = Shader.PropertyToID("_FumenVoxelParams");
        static readonly int VoxelBoundsId = Shader.PropertyToID("_FumenVoxelBounds");
        static readonly int VoxelParamsCoarseId = Shader.PropertyToID("_FumenVoxelParamsCoarse");
        static readonly int VoxelBoundsCoarseId = Shader.PropertyToID("_FumenVoxelBoundsCoarse");
        static readonly int VoxelOriginId = Shader.PropertyToID("_FumenVoxelOrigin");
        static readonly int VoxelPrevOriginId = Shader.PropertyToID("_FumenVoxelPrevOrigin");
        static readonly int GeometryId = Shader.PropertyToID("_FumenGeometry");
        static readonly int GeometryNormalId = Shader.PropertyToID("_FumenGeometryNormal");
        static readonly int GeometryROId = Shader.PropertyToID("_FumenGeometryRO");
        static readonly int GeometryNormalROId = Shader.PropertyToID("_FumenGeometryNormalRO");
        static readonly int TrianglesId = Shader.PropertyToID("_FumenTriangles");
        static readonly int InstancesId = Shader.PropertyToID("_FumenInstances");
        static readonly int TriangleCountId = Shader.PropertyToID("_FumenTriangleCount");
        static readonly int SunDirId = Shader.PropertyToID("_FumenSunDir");
        static readonly int SunColorId = Shader.PropertyToID("_FumenSunColor");
        static readonly int AmbientId = Shader.PropertyToID("_FumenAmbient");

        readonly Material material;
        readonly ComputeShader voxelShader;
        readonly int updateKernel, injectKernel, clearKernel, voxelizeKernel, lightKernel;
        readonly FumenFeature.Settings s;
        readonly FumenSceneGeometry sceneGeometry = new();
        readonly Dictionary<Camera, History> histories = new();
        // One block per pass: values are copied into the command buffer at draw time.
        readonly MaterialPropertyBlock[] props = { new(), new(), new(), new() };

        public FumenPass(Material material, ComputeShader voxelShader, FumenFeature.Settings settings)
        {
            this.material = material;
            this.voxelShader = voxelShader;
            if (voxelShader != null)
            {
                updateKernel = voxelShader.FindKernel("Update");
                injectKernel = voxelShader.FindKernel("Inject");
                clearKernel = voxelShader.FindKernel("GeometryClear");
                voxelizeKernel = voxelShader.FindKernel("Voxelize");
                lightKernel = voxelShader.FindKernel("Light");
            }
            s = settings;
            requiresIntermediateTexture = true;
        }

        public override void RecordRenderGraph(RenderGraph rg, ContextContainer frameData)
        {
            var res = frameData.Get<UniversalResourceData>();
            var cam = frameData.Get<UniversalCameraData>();
            if (res.isActiveTargetBackBuffer) return;
            if (cam.cameraType == CameraType.Preview || cam.cameraType == CameraType.Reflection) return;
            if (cam.cameraTargetDescriptor.msaaSamples > 1) return; // MSAA color cannot be sampled as Texture2D.

            TextureHandle color = res.activeColorTexture;
            TextureHandle depth = res.cameraDepthTexture;
            TextureHandle normals = res.cameraNormalsTexture;
            TextureHandle motion = res.motionVectorColor;
            if (!depth.IsValid() || !normals.IsValid() || !motion.IsValid()) return;

            int div = s.halfResolution ? 2 : 1;
            int w = Mathf.Max(1, cam.cameraTargetDescriptor.width / div);
            int h = Mathf.Max(1, cam.cameraTargetDescriptor.height / div);

            // Ping-pong history per camera. Swap first: last frame's write is this frame's read.
            if (!histories.TryGetValue(cam.camera, out var hist))
            {
                PruneDestroyedCameras();
                histories.Add(cam.camera, hist = new History());
            }
            (hist.read, hist.write) = (hist.write, hist.read);
            var rtDesc = new RenderTextureDescriptor(w, h, GraphicsFormat.R16G16B16A16_SFloat, 0);
            bool reset = RenderingUtils.ReAllocateHandleIfNeeded(ref hist.read, rtDesc, FilterMode.Bilinear, TextureWrapMode.Clamp, name: "Fumen_History");
            reset |= RenderingUtils.ReAllocateHandleIfNeeded(ref hist.write, rtDesc, FilterMode.Bilinear, TextureWrapMode.Clamp, name: "Fumen_History");

            // Two camera-centered caches share a resolution; the far cache uses 4x larger voxels.
            int n = s.voxelResolution;
            bool world = s.worldFallback && voxelShader != null;
            bool[] voxelReset = new bool[VoxelCascadeCount];
            var sizes = new float[VoxelCascadeCount];
            var voxelParams = new Vector4[VoxelCascadeCount];
            var origins = new Vector3Int[VoxelCascadeCount];
            var prevOrigins = new Vector3Int[VoxelCascadeCount];
            var voxelTextures = new TextureHandle[VoxelCascadeCount];
            var geometryTextures = new TextureHandle[VoxelCascadeCount];
            var geometryNormalTextures = new TextureHandle[VoxelCascadeCount];
            var originParams = new int[VoxelCascadeCount][];
            var prevOriginParams = new int[VoxelCascadeCount][];
            bool meshes = s.meshVoxelization && world;
            for (int i = 0; i < VoxelCascadeCount; i++)
            {
                sizes[i] = s.voxelSize * (i == 0 ? 1f : 4f);
                if (hist.voxels[i] == null || hist.voxels[i].rt.volumeDepth != n)
                {
                    hist.voxels[i]?.Release();
                    hist.voxels[i] = RTHandles.Alloc(n, n, slices: n, dimension: TextureDimension.Tex3D,
                        colorFormat: GraphicsFormat.R16G16B16A16_SFloat, filterMode: FilterMode.Bilinear,
                        wrapMode: TextureWrapMode.Repeat, enableRandomWrite: true, name: i == 0 ? "Fumen_Voxels_Fine" : "Fumen_Voxels_Coarse");
                    voxelReset[i] = true;
                }
                if (meshes && (hist.geometry[i] == null || hist.geometry[i].rt.volumeDepth != n))
                {
                    hist.geometry[i]?.Release();
                    hist.geometryNormal[i]?.Release();
                    hist.geometry[i] = AllocGeometry(n, i == 0 ? "Fumen_Geometry_Fine" : "Fumen_Geometry_Coarse");
                    hist.geometryNormal[i] = AllocGeometry(n, i == 0 ? "Fumen_GeometryNormal_Fine" : "Fumen_GeometryNormal_Coarse");
                }
                if (hist.voxelSize[i] != sizes[i])
                {
                    hist.voxelSize[i] = sizes[i];
                    voxelReset[i] = true;
                }
                origins[i] = Vector3Int.FloorToInt(cam.worldSpaceCameraPos / sizes[i]) - Vector3Int.one * (n / 2);
                prevOrigins[i] = voxelReset[i] ? origins[i] : hist.voxelOrigin[i];
                hist.voxelOrigin[i] = origins[i];
                voxelParams[i] = new Vector4(sizes[i], n, s.voxelDecay, world ? s.worldSteps : 0);
                originParams[i] = new[] { origins[i].x, origins[i].y, origins[i].z, voxelReset[i] ? 1 : 0 };
                prevOriginParams[i] = new[] { prevOrigins[i].x, prevOrigins[i].y, prevOrigins[i].z, 0 };
                voxelTextures[i] = rg.ImportTexture(hist.voxels[i]);
                if (meshes)
                {
                    geometryTextures[i] = rg.ImportTexture(hist.geometry[i]);
                    geometryNormalTextures[i] = rg.ImportTexture(hist.geometryNormal[i]);
                }
            }
            Vector3 voxelMin = (Vector3)origins[0] * sizes[0];
            Vector3 coarseVoxelMin = (Vector3)origins[1] * sizes[1];

            Matrix4x4 view = cam.GetViewMatrix();
            Matrix4x4 vp = GL.GetGPUProjectionMatrix(cam.GetProjectionMatrix(), true) * view;
            Matrix4x4 invVP = vp.inverse;
            var texel = new Vector4(1f / w, 1f / h, w, h);
            foreach (var p in props)
            {
                p.SetMatrix(VPId, vp);
                p.SetMatrix(InvVPId, invVP);
                p.SetMatrix(ViewId, view);
                p.SetVector(ParamsId, new Vector4(s.intensity, s.aoStrength, s.maxDistance, s.thickness));
                p.SetVector(Params2Id, new Vector4(s.raysPerPixel, s.steps, s.temporalBlend, s.denoiseRadius));
                p.SetVector(TexelId, texel);
                p.SetFloat(FrameId, Time.renderedFrameCount % 1024);
                p.SetFloat(HistoryValidId, reset ? 0 : 1);
                p.SetVector(VoxelParamsId, voxelParams[0]);
                p.SetVector(VoxelBoundsId, new Vector4(voxelMin.x, voxelMin.y, voxelMin.z, n * sizes[0]));
                p.SetVector(VoxelParamsCoarseId, voxelParams[1]);
                p.SetVector(VoxelBoundsCoarseId, new Vector4(coarseVoxelMin.x, coarseVoxelMin.y, coarseVoxelMin.z, n * sizes[1]));
            }

            var giDesc = new TextureDesc(w, h)
            {
                colorFormat = GraphicsFormat.R16G16B16A16_SFloat,
                filterMode = FilterMode.Bilinear,
                wrapMode = TextureWrapMode.Clamp,
                clearBuffer = false,
                name = "Fumen_Trace",
            };
            TextureHandle trace = rg.CreateTexture(giDesc);
            giDesc.name = "Fumen_Denoised";
            TextureHandle denoised = rg.CreateTexture(giDesc);

            var outDesc = rg.GetTextureDesc(color);
            outDesc.name = "Fumen_Output";
            outDesc.clearBuffer = false;
            TextureHandle output = rg.CreateTexture(outDesc);

            TextureHandle histRead = rg.ImportTexture(hist.read);
            TextureHandle histWrite = rg.ImportTexture(hist.write);

            if (world)
            {
                using var builder = rg.AddComputePass<VoxelPassData>("Fumen Voxels", out var data);
                data.cs = voxelShader;
                data.updateKernel = updateKernel;
                data.injectKernel = injectKernel;
                data.resolution = n;
                data.injectW = w;
                data.injectH = h;
                data.voxels = voxelTextures;
                data.voxelParams = voxelParams;
                data.origin = originParams;
                data.prevOrigin = prevOriginParams;
                data.depth = depth;
                data.color = color;
                data.texel = texel;
                data.invVP = invVP;
                for (int i = 0; i < VoxelCascadeCount; i++) builder.UseTexture(voxelTextures[i], AccessFlags.ReadWrite);
                builder.UseTexture(depth);
                builder.UseTexture(color);
                builder.AllowPassCulling(false);
                if (meshes)
                {
                    data.clearKernel = clearKernel;
                    data.voxelizeKernel = voxelizeKernel;
                    data.lightKernel = lightKernel;
                    data.triangleCount = sceneGeometry.TriangleCount;
                    data.triangles = sceneGeometry.Triangles;
                    data.instances = sceneGeometry.Instances;
                    data.geometry = geometryTextures;
                    data.geometryNormal = geometryNormalTextures;
                    for (int i = 0; i < VoxelCascadeCount; i++)
                    {
                        builder.UseTexture(geometryTextures[i], AccessFlags.ReadWrite);
                        builder.UseTexture(geometryNormalTextures[i], AccessFlags.ReadWrite);
                    }
                    SetSun(frameData.Get<UniversalLightData>(), data);
                    if (sceneGeometry.Update(s.voxelizeLayers, s.maxTriangles))
                    {
                        data.triangleCount = sceneGeometry.TriangleCount;
                        data.triangles = sceneGeometry.Triangles;
                        data.instances = sceneGeometry.Instances;
                    }
                    else data.triangleCount = 0;
                }
                else
                {
                    data.triangleCount = 0;
                }
                builder.SetRenderFunc(static (VoxelPassData d, ComputeGraphContext ctx) =>
                {
                    var cmd = ctx.cmd;
                    cmd.SetComputeVectorParam(d.cs, TexelId, d.texel);
                    cmd.SetComputeMatrixParam(d.cs, InvVPId, d.invVP);

                    int groups = (d.resolution + 3) / 4;
                    for (int i = 0; i < VoxelCascadeCount; i++)
                    {
                        cmd.SetComputeVectorParam(d.cs, VoxelParamsId, d.voxelParams[i]);
                        cmd.SetComputeIntParams(d.cs, VoxelOriginId, d.origin[i]);
                        cmd.SetComputeIntParams(d.cs, VoxelPrevOriginId, d.prevOrigin[i]);
                        var voxels = (RTHandle)d.voxels[i];
                        cmd.SetComputeTextureParam(d.cs, d.updateKernel, VoxelsId, voxels);
                        cmd.DispatchCompute(d.cs, d.updateKernel, groups, groups, groups);

                        if (d.triangleCount > 0)
                        {
                            var geometry = (RTHandle)d.geometry[i];
                            var geometryNormal = (RTHandle)d.geometryNormal[i];
                            cmd.SetComputeTextureParam(d.cs, d.clearKernel, GeometryId, geometry);
                            cmd.SetComputeTextureParam(d.cs, d.clearKernel, GeometryNormalId, geometryNormal);
                            cmd.DispatchCompute(d.cs, d.clearKernel, groups, groups, groups);

                            cmd.SetComputeIntParam(d.cs, TriangleCountId, d.triangleCount);
                            cmd.SetComputeBufferParam(d.cs, d.voxelizeKernel, TrianglesId, d.triangles);
                            cmd.SetComputeBufferParam(d.cs, d.voxelizeKernel, InstancesId, d.instances);
                            cmd.SetComputeTextureParam(d.cs, d.voxelizeKernel, GeometryId, geometry);
                            cmd.SetComputeTextureParam(d.cs, d.voxelizeKernel, GeometryNormalId, geometryNormal);
                            cmd.DispatchCompute(d.cs, d.voxelizeKernel, (d.triangleCount + 63) / 64, 1, 1);
                        }

                        cmd.SetComputeTextureParam(d.cs, d.injectKernel, VoxelsId, voxels);
                        cmd.SetComputeTextureParam(d.cs, d.injectKernel, DepthId, (RTHandle)d.depth);
                        cmd.SetComputeTextureParam(d.cs, d.injectKernel, ColorId, (RTHandle)d.color);
                        cmd.DispatchCompute(d.cs, d.injectKernel, (d.injectW + 7) / 8, (d.injectH + 7) / 8, 1);

                        // After inject, so radiance the camera saw stays in front of estimated lighting.
                        if (d.triangleCount > 0)
                        {
                            cmd.SetComputeVectorParam(d.cs, SunDirId, d.sunDir);
                            cmd.SetComputeVectorParam(d.cs, SunColorId, d.sunColor);
                            cmd.SetComputeVectorParam(d.cs, AmbientId, d.ambient);
                            cmd.SetComputeTextureParam(d.cs, d.lightKernel, VoxelsId, voxels);
                            cmd.SetComputeTextureParam(d.cs, d.lightKernel, GeometryROId, (RTHandle)d.geometry[i]);
                            cmd.SetComputeTextureParam(d.cs, d.lightKernel, GeometryNormalROId, (RTHandle)d.geometryNormal[i]);
                            cmd.DispatchCompute(d.cs, d.lightKernel, groups, groups, groups);
                        }
                    }
                });
            }

            Draw(rg, "Fumen Trace", Pass.Trace, trace, (ColorId, color), (DepthId, depth), (NormalsId, normals),
                (VoxelsId, voxelTextures[0]), (VoxelsCoarseId, voxelTextures[1]));
            Draw(rg, "Fumen Temporal", Pass.Temporal, histWrite, (TraceId, trace), (HistoryId, histRead), (MotionId, motion));
            Draw(rg, "Fumen Denoise", Pass.Denoise, denoised, (GIId, histWrite), (DepthId, depth), (NormalsId, normals));
            Draw(rg, "Fumen Composite", Pass.Composite, output, (ColorId, color), (GIId, denoised));

            res.cameraColor = output;
        }

        void Draw(RenderGraph rg, string name, Pass pass, TextureHandle target, params (int id, TextureHandle tex)[] inputs)
        {
            using var builder = rg.AddRasterRenderPass<PassData>(name, out var data);
            data.material = material;
            data.pass = (int)pass;
            data.props = props[(int)pass];
            data.textures.Clear();
            foreach (var input in inputs)
            {
                builder.UseTexture(input.tex);
                data.textures.Add(input);
            }
            builder.SetRenderAttachment(target, 0, AccessFlags.Write);
            builder.SetRenderFunc(static (PassData d, RasterGraphContext ctx) =>
            {
                foreach (var (id, tex) in d.textures) d.props.SetTexture(id, (RTHandle)tex);
                ctx.cmd.DrawProcedural(Matrix4x4.identity, d.material, d.pass, MeshTopology.Triangles, 3, 1, d.props);
            });
        }

        static RTHandle AllocGeometry(int n, string name) => RTHandles.Alloc(n, n, slices: n, dimension: TextureDimension.Tex3D,
            colorFormat: GraphicsFormat.R8G8B8A8_UNorm, filterMode: FilterMode.Point, enableRandomWrite: true, name: name);

        void SetSun(UniversalLightData lights, VoxelPassData d)
        {
            d.sunDir = new Vector4(0, 1, 0, s.shadowSteps);
            d.sunColor = Vector4.zero;
            if (lights.mainLightIndex >= 0)
            {
                var sun = lights.visibleLights[lights.mainLightIndex];
                Vector3 toLight = -sun.localToWorldMatrix.GetColumn(2);
                d.sunDir = new Vector4(toLight.x, toLight.y, toLight.z, s.shadowSteps);
                d.sunColor = sun.finalColor; // URP Lambert: radiance = albedo * finalColor * N.L
            }
            // shortcut: sky-up ambient from the ambient probe, no per-direction SH; upgrade by evaluating SH at the voxel normal.
            var probe = RenderSettings.ambientProbe;
            var up = new Color[1];
            probe.Evaluate(new[] { Vector3.up }, up);
            d.ambient = up[0];
        }

        void PruneDestroyedCameras()
        {
            foreach (var cam in new List<Camera>(histories.Keys))
            {
                if (cam != null) continue; // Unity null check: true for destroyed cameras.
                histories[cam].Release();
                histories.Remove(cam);
            }
        }

        public void Dispose()
        {
            foreach (var h in histories.Values) h.Release();
            histories.Clear();
            sceneGeometry.Dispose();
        }
    }
}
