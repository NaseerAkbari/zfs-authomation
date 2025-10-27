#!/bin/bash

# ZFS Snapshot Manager
# Must be run as root

set -e

# Configuration
POOL_NAME="rpool"
DATASET_NAME="rpool/ROOT/zfsroot"
FULL_DATASET="$DATASET_NAME"
SNAPSHOT_PREFIX="manual"
MOUNTPOINT="/"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Helper functions
print_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "This script must be run as root"
        exit 1
    fi
}

check_zfs_available() {
    if ! command -v zfs >/dev/null 2>&1; then
        print_error "ZFS is not available on this system"
        exit 1
    fi
}

check_dataset_exists() {
    if ! zfs list -H "$FULL_DATASET" >/dev/null 2>&1; then
        print_error "Dataset $FULL_DATASET does not exist"
        exit 1
    fi
}

generate_snapshot_name() {
    local timestamp=$(date +"%Y%m%d_%H%M%S")
    echo "${FULL_DATASET}@${SNAPSHOT_PREFIX}_${timestamp}"
}

list_snapshots() {
    print_info "Available snapshots for $FULL_DATASET:"
    echo "=========================================="
    
    local snapshots=$(zfs list -t snapshot -H -o name,creation | grep "^${FULL_DATASET}@" | sort -k2)
    
    if [[ -z "$snapshots" ]]; then
        print_warning "No snapshots found for $FULL_DATASET"
        return
    fi
    
    local count=1
    while IFS=$'\t' read -r name creation; do
        echo "$count. $name"
        echo "   Created: $creation"
        ((count++))
    done <<< "$snapshots"
    echo "=========================================="
}

create_snapshot() {
    local snapshot_name=$(generate_snapshot_name)
    
    print_info "Creating snapshot: $snapshot_name"
    
    if zfs snapshot "$snapshot_name"; then
        print_success "Snapshot created successfully: $snapshot_name"
        return 0
    else
        print_error "Failed to create snapshot"
        return 1
    fi
}

delete_snapshot() {
    local snapshot_name="$1"
    
    if [[ -z "$snapshot_name" ]]; then
        print_error "Snapshot name is required for deletion"
        return 1
    fi

    # Auto-complete snapshot name if only suffix provided
    if [[ ! "$snapshot_name" == *"@"* ]]; then
        snapshot_name="${FULL_DATASET}@${snapshot_name}"
    fi
    
    # Check if snapshot exists
    if ! zfs list -H -t snapshot "$snapshot_name" >/dev/null 2>&1; then
        print_error "Snapshot $snapshot_name does not exist"
        return 1
    fi
    
    print_warning "You are about to delete snapshot: $snapshot_name"
    read -p "Are you sure? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        if zfs destroy "$snapshot_name"; then
            print_success "Snapshot deleted successfully: $snapshot_name"
            return 0
        else
            print_error "Failed to delete snapshot"
            return 1
        fi
    else
        print_info "Deletion cancelled"
        return 0
    fi
}

revert_to_snapshot() {
    local snapshot_name="$1"
    
    if [[ -z "$snapshot_name" ]]; then
        print_error "Snapshot name is required for revert"
        return 1
    fi

    # Auto-complete snapshot name if only suffix provided
    if [[ ! "$snapshot_name" == *"@"* ]]; then
        snapshot_name="${FULL_DATASET}@${snapshot_name}"
    fi
    
    # Check if snapshot exists
    if ! zfs list -H -t snapshot "$snapshot_name" >/dev/null 2>&1; then
        print_error "Snapshot $snapshot_name does not exist"
        return 1
    fi
    
    print_warning "=== DANGEROUS OPERATION ==="
    print_warning "You are about to revert $FULL_DATASET to snapshot: $snapshot_name"
    print_warning "This will destroy all changes made since the snapshot was taken!"
    echo
    
    read -p "Are you absolutely sure? (type 'YES' to confirm): " -r
    if [[ "$REPLY" != "YES" ]]; then
        print_info "Revert cancelled"
        return 0
    fi
    
    # Create a backup snapshot before reverting
    local backup_snapshot="${FULL_DATASET}@pre_revert_$(date +"%Y%m%d_%H%M%S")"
    print_info "Creating backup snapshot: $backup_snapshot"
    zfs snapshot "$backup_snapshot"
    
    # Revert to snapshot using rollback (no unmount needed for ZFS)
    print_info "Reverting to snapshot: $snapshot_name"
    if zfs rollback -r "$snapshot_name"; then
        print_success "Successfully reverted to snapshot: $snapshot_name"
        print_success "Backup snapshot created: $backup_snapshot"
        print_warning "You may need to reboot for changes to take full effect"
        return 0
    else
        print_error "Failed to revert to snapshot"
        return 1
    fi
}

rollback_to_snapshot() {
    local snapshot_name="$1"
    
    if [[ -z "$snapshot_name" ]]; then
        print_error "Snapshot name is required for rollback"
        return 1
    fi

    # Auto-complete snapshot name if only suffix provided
    if [[ ! "$snapshot_name" == *"@"* ]]; then
        snapshot_name="${FULL_DATASET}@${snapshot_name}"
    fi
    
    # Check if snapshot exists
    if ! zfs list -H -t snapshot "$snapshot_name" >/dev/null 2>&1; then
        print_error "Snapshot $snapshot_name does not exist"
        return 1
    fi
    
    print_warning "=== DANGEROUS OPERATION ==="
    print_warning "You are about to rollback $FULL_DATASET to snapshot: $snapshot_name"
    print_warning "This will destroy any intermediate snapshots and all changes!"
    echo
    
    read -p "Are you absolutely sure? (type 'YES' to confirm): " -r
    if [[ "$REPLY" != "YES" ]]; then
        print_info "Rollback cancelled"
        return 0
    fi
    
    # Rollback to snapshot (destroys intermediate snapshots)
    print_info "Rolling back to snapshot: $snapshot_name"
    if zfs rollback "$snapshot_name"; then
        print_success "Successfully rolled back to snapshot: $snapshot_name"
        print_warning "You may need to reboot for changes to take full effect"
        return 0
    else
        print_error "Failed to rollback to snapshot"
        return 1
    fi
}

delete_old_snapshots() {
    local keep_count="$1"
    
    if [[ -z "$keep_count" ]] || ! [[ "$keep_count" =~ ^[0-9]+$ ]]; then
        print_error "Please provide a valid number of snapshots to keep"
        return 1
    fi
    
    local snapshots=($(zfs list -t snapshot -H -o name | grep "^${FULL_DATASET}@" | sort))
    local total_snapshots=${#snapshots[@]}
    local delete_count=$((total_snapshots - keep_count))
    
    if [[ $delete_count -le 0 ]]; then
        print_info "No snapshots to delete (keeping $keep_count newest)"
        return 0
    fi
    
    print_info "Found $total_snapshots snapshots, will delete $delete_count oldest"
    
    for ((i=0; i<delete_count; i++)); do
        local snapshot_to_delete="${snapshots[$i]}"
        print_info "Deleting: $snapshot_to_delete"
        zfs destroy "$snapshot_to_delete"
    done
    
    print_success "Deleted $delete_count old snapshots, kept $keep_count newest"
}

show_usage() {
    cat << EOF
ZFS Snapshot Manager

Usage: $0 [COMMAND] [OPTIONS]

Commands:
  list                           List all snapshots
  create                         Create a new snapshot
  delete <snapshot_name>         Delete a specific snapshot
  revert <snapshot_name>         Revert to snapshot (safe - keeps intermediate snapshots)
  rollback <snapshot_name>       Rollback to snapshot (destroys intermediate snapshots)
  cleanup <count>                Delete old snapshots, keep specified count
  help                           Show this help message

Snapshot Operations Explained:

REVERT (Safe):
  - Reverts system to a specific snapshot
  - Preserves all intermediate snapshots between current and target
  - Creates a backup snapshot before reverting
  - Use for: System recovery, testing, safe rollbacks

ROLLBACK (Destructive):
  - Rolls back to a specific snapshot  
  - DESTROYS all intermediate snapshots between current and target
  - No backup created (more dangerous)
  - Use for: Cleaning up snapshot chain, when you're sure

Examples:
  $0 list
  $0 create
  $0 delete manual_20231201_120000              (auto-completes full name)
  $0 revert manual_20231201_120000              (safe with backup)
  $0 rollback manual_20231201_120000            (destructive)
  $0 cleanup 5

Note: 
- Always be extremely careful with revert/rollback operations
- Reboot may be required after reverting root filesystem
- Use 'revert' for safety, 'rollback' for cleaning up snapshots
EOF
}

# Main script execution
main() {
    check_root
    check_zfs_available
    check_dataset_exists
    
    local command="$1"
    local argument="$2"
    
    case "$command" in
        "list")
            list_snapshots
            ;;
        "create")
            create_snapshot
            ;;
        "delete")
            if [[ -z "$argument" ]]; then
                print_error "Snapshot name is required for deletion"
                echo "Usage: $0 delete <snapshot_name>"
                exit 1
            fi
            delete_snapshot "$argument"
            ;;
        "revert")
            if [[ -z "$argument" ]]; then
                print_error "Snapshot name is required for revert"
                echo "Usage: $0 revert <snapshot_name>"
                exit 1
            fi
            revert_to_snapshot "$argument"
            ;;
        "rollback")
            if [[ -z "$argument" ]]; then
                print_error "Snapshot name is required for rollback"
                echo "Usage: $0 rollback <snapshot_name>"
                exit 1
            fi
            rollback_to_snapshot "$argument"
            ;;
        "cleanup")
            if [[ -z "$argument" ]]; then
                print_error "Number of snapshots to keep is required"
                echo "Usage: $0 cleanup <count>"
                exit 1
            fi
            delete_old_snapshots "$argument"
            ;;
        "help"|"")
            show_usage
            ;;
        *)
            print_error "Unknown command: $command"
            show_usage
            exit 1
            ;;
    esac
}

# Run main function with all arguments
main "$@"
