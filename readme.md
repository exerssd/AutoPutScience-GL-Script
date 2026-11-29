# Auto Science Lite

`auto_science.lua` is a Lua automation script for placing Science Stations and setting up a connected portal row in a Growtopia world.

## Features

- Automatically configures Path Markers and Portals.
- Places Science Stations across the world in row order.
- Rechecks unfinished rows and runs several final passes.
- Preserves a configurable 10x5 room area in the lower-left corner.
- Detects common Portal item IDs when the configured ID is unavailable.
- Collects floating Science Station drops as restock.
- Stops automatically when inventory is empty and no restock is available.
- Shows status and inventory-related messages in the console and notifications.

## Requirements

- A Lua-compatible Growtopia automation host that provides the script API used by this file.
- Enter the target world before starting the script.
- Science Station, Path Marker, and Portal items in inventory.

Default item IDs:

| Item | Default ID |
|---|---:|
| Science Station | 928 |
| Path Marker | 1684 |
| Portal | 546 |

If the item IDs differ on the current host or world, update them through the script UI.

## Installation

1. Place `auto_science.lua` in a location accessible to your Lua automation host.
2. Load the script in the host.
3. Enter the world where the automation should run.
4. Wait for `Loaded Auto Science Lite` to appear.

## Usage

Open the **Auto Science Lite** module and configure it if needed:

1. Set the Science Station, Portal, and Path Marker item IDs.
2. Enable or disable **Auto Setup Portal**.
3. Enable or disable **Room Guard (Pojok Kiri)**.
4. Enable or disable **Auto Restock Floating**.
5. Adjust the placement delays if necessary.
6. Toggle **Start / Stop** to run or stop the script.

The script enables ModFly and Antibounce while it starts. Turning **Start / Stop** off stops the current run.

## Workflow

1. The script detects the world size and computes the portal rows.
2. With portal setup enabled, it:
   - Places Path Markers from left to right at `y=0`.
   - Places portals from left to right below the marker row.
   - Assigns sequential portal destinations and verifies their configuration.
3. It places Science Stations in alternating row directions.
4. It retries incomplete rows and performs up to six final passes.
5. If station stock is exhausted, it searches for floating Science Station items unless restocking is disabled.

The room guard keeps a lower-left area empty and moves portal placement away from that restricted area. The default room size is 10 tiles wide by 5 tiles high.

## UI Settings

| Setting | Default | Description |
|---|---:|---|
| Station Item ID | 928 | Item ID used when placing stations |
| Portal Item ID | 546 | Portal item ID; common portal IDs are detected if needed |
| Path Marker Item ID | 1684 | Item ID used for markers |
| Min Place Delay | 55 ms | Minimum randomized placement delay |
| Max Place Delay | 105 ms | Maximum randomized placement delay |
| Auto Setup Portal | On | Place and configure the portal row |
| Room Guard | On | Preserve the lower-left room area |
| Auto Restock Floating | On | Collect nearby floating station drops |

## Notes

- The script can stop before completion if required items are missing.
- Final progress is reported as the number of valid station target tiles still missed.
- Placement failures are retried, but a tile may remain missed if it is blocked or unreachable.
- Automated use may violate the rules of the service or platform. Use it only in environments and worlds where automation is permitted.
