using System.Collections.Generic;
using UnityEngine;
using UnityEngine.SceneManagement;

namespace Fumen
{
    /// <summary>
    /// Scene triangles for mesh voxelization. Triangles are gathered once in local space. Each frame only the
    /// instance transforms upload, so moving objects stay correct. Scene loads and editor hierarchy changes
    /// trigger a rebuild; after spawning or removing renderers at runtime, call FumenFeature.MarkGeometryDirty().
    /// </summary>
    class FumenSceneGeometry : System.IDisposable
    {
        static int version;
        public static void MarkAllDirty() => version++;

        static FumenSceneGeometry()
        {
            SceneManager.sceneLoaded += (_, _) => version++;
            SceneManager.sceneUnloaded += _ => version++;
#if UNITY_EDITOR
            UnityEditor.EditorApplication.hierarchyChanged += () => version++;
#endif
        }

        readonly List<Renderer> renderers = new(); // one entry per instance (renderer + submesh)
        readonly List<Vector4> albedos = new();
        Vector4[] instanceData = System.Array.Empty<Vector4>();
        int builtVersion = -1, builtLayers, builtMax;

        /// <summary>3 float4 per triangle: local-space vertices, instance index in the first w.</summary>
        public GraphicsBuffer Triangles { get; private set; }
        /// <summary>4 float4 per instance: localToWorld rows 0-2, linear albedo.</summary>
        public GraphicsBuffer Instances { get; private set; }
        public int TriangleCount { get; private set; }

        /// <returns>False when there is nothing to voxelize.</returns>
        public bool Update(LayerMask layers, int maxTriangles)
        {
            if (builtVersion != version || builtLayers != layers.value || builtMax != maxTriangles)
                Rebuild(layers, maxTriangles);
            if (TriangleCount == 0) return false;

            for (int i = 0; i < renderers.Count; i++)
            {
                var r = renderers[i];
                // Destroyed or hidden: a zero matrix collapses its triangles, which the voxelizer skips.
                Matrix4x4 m = r != null && r.enabled && r.gameObject.activeInHierarchy ? r.localToWorldMatrix : Matrix4x4.zero;
                instanceData[i * 4] = m.GetRow(0);
                instanceData[i * 4 + 1] = m.GetRow(1);
                instanceData[i * 4 + 2] = m.GetRow(2);
                instanceData[i * 4 + 3] = albedos[i];
            }
            Instances.SetData(instanceData);
            return true;
        }

        void Rebuild(LayerMask layers, int maxTriangles)
        {
            builtVersion = version;
            builtLayers = layers.value;
            builtMax = maxTriangles;
            Dispose();

            var tris = new List<Vector4>();
            var verts = new List<Vector3>();
            var indices = new List<int>();
            int unreadable = 0;
            bool truncated = false;
            foreach (var mf in Object.FindObjectsByType<MeshFilter>(FindObjectsSortMode.None))
            {
                var mesh = mf.sharedMesh;
                if (mesh == null || !mf.TryGetComponent<MeshRenderer>(out var r)) continue;
                if ((layers.value & (1 << mf.gameObject.layer)) == 0) continue;
                if (!mesh.isReadable)
                {
                    unreadable++;
                    continue;
                }
                mesh.GetVertices(verts);
                var materials = r.sharedMaterials;
                for (int sub = 0; sub < mesh.subMeshCount; sub++)
                {
                    if (mesh.GetTopology(sub) != MeshTopology.Triangles) continue;
                    mesh.GetTriangles(indices, sub);
                    if (tris.Count / 3 + indices.Count / 3 > maxTriangles)
                    {
                        truncated = true;
                        break;
                    }
                    float instance = renderers.Count;
                    renderers.Add(r);
                    albedos.Add(Albedo(sub < materials.Length ? materials[sub] : null));
                    for (int t = 0; t + 2 < indices.Count; t += 3)
                    {
                        Vector3 a = verts[indices[t]];
                        tris.Add(new Vector4(a.x, a.y, a.z, instance));
                        tris.Add(verts[indices[t + 1]]);
                        tris.Add(verts[indices[t + 2]]);
                    }
                }
                if (truncated) break;
            }
            if (unreadable > 0)
                Debug.LogWarning($"Fumen: skipped {unreadable} meshes for voxelization. Enable Read/Write in their import settings.");
            if (truncated)
                Debug.LogWarning($"Fumen: voxelization stopped at Max Triangles ({maxTriangles}).");

            TriangleCount = tris.Count / 3;
            if (TriangleCount == 0) return;
            Triangles = new GraphicsBuffer(GraphicsBuffer.Target.Structured, tris.Count, 16);
            Triangles.SetData(tris);
            instanceData = new Vector4[renderers.Count * 4];
            Instances = new GraphicsBuffer(GraphicsBuffer.Target.Structured, instanceData.Length, 16);
        }

        // shortcut: material color only, no texture average; upgrade by averaging _BaseMap's smallest mip.
        static Vector4 Albedo(Material m)
        {
            Color c = m == null ? Color.gray
                : m.HasColor("_BaseColor") ? m.GetColor("_BaseColor")
                : m.HasColor("_Color") ? m.GetColor("_Color")
                : Color.gray;
            return c.linear;
        }

        public void Dispose()
        {
            Triangles?.Release();
            Instances?.Release();
            Triangles = null;
            Instances = null;
            TriangleCount = 0;
            renderers.Clear();
            albedos.Clear();
        }
    }
}
