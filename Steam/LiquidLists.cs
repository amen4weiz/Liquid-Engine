// This file is subject to the terms and conditions defined
// in file 'LICENSE', which is part of this source code package.

// Liquid Engine's read-only Workshop list adapter for DepotDownloader / SteamKit2.
using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using SteamKit2;
using SteamKit2.Internal;

namespace DepotDownloader
{
    internal static class LiquidLists
    {
        private const uint AppId = 431960;
        private const uint PageSize = 30;
        private const uint Limit = 3000;

        public static async Task<ulong[]> ReadAsync(Steam3Session session, bool subscriptions)
        {
            if (!session.IsLoggedOn || session.AccountID == 0)
                throw new InvalidOperationException("Steam is not signed in.");

            var owner = session.AccountID;
            var ids = new List<ulong>();
            var seen = new HashSet<ulong>();
            uint? total = null;

            // Page numbers are one-based. Count positions in Steam's list, not
            // unique IDs: removed and duplicate entries still occupy positions.
            for (uint offset = 0; offset < Limit; offset += PageSize)
            {
                var response = await session.Files.GetUserFiles(new CPublishedFile_GetUserFiles_Request
                {
                    steamid = owner,
                    appid = AppId,
                    type = subscriptions ? "mysubscriptions" : "myfavorites",
                    ids_only = true,
                    page = 1 + offset / PageSize,
                    numperpage = PageSize,
                    return_vote_data = false,
                    return_kv_tags = false,
                    return_short_description = false
                });

                if (response.Result != EResult.OK || response.Body == null)
                    throw new InvalidOperationException($"Steam Workshop list request failed ({response.Result}).");

                var body = response.Body;
                if (body.ShouldSerializetotal())
                    total = body.total;

                var rows = body.publishedfiledetails;
                if (rows.Count == 0)
                {
                    // A missing page must not replace a previously synced list
                    // with a false empty or partial result.
                    if (total.HasValue && offset < total.Value)
                        throw new InvalidOperationException("Steam returned an incomplete Workshop list.");
                    break;
                }

                foreach (var row in rows)
                {
                    if (row != null && row.publishedfileid != 0 && seen.Add(row.publishedfileid))
                        ids.Add(row.publishedfileid);
                    if (ids.Count >= Limit)
                        return ids.ToArray();
                }

                // When Steam provides a total, a sparse page is not necessarily
                // the final page. Otherwise use the normal short-page convention.
                if (total.HasValue ? offset + PageSize >= total.Value : rows.Count < PageSize)
                    break;
            }

            return ids.ToArray();
        }
    }
}
