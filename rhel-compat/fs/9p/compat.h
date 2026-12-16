/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Compatibility with kernel API differences between RHEL 10 kernels.
 *
 * All RHEL 10 kernels report 6.12.0, but API changes get backported in
 * z-streams, so version checks can't tell them apart. Instead, Kbuild probes
 * the target kernel's headers and defines HAVE_* for each change below.
 */
#ifndef FS_9P_COMPAT_H
#define FS_9P_COMPAT_H

#include <linux/err.h>
#include <linux/fs.h>
#include <linux/netfs.h>
#include <linux/spinlock.h>

/*
 * ->mkdir(): newer kernels return a struct dentry * (NULL on success or an
 * ERR_PTR), older kernels an int. The implementations follow the new
 * convention; on older kernels the inode_operations use a wrapper instead.
 *
 * Usage: V9FS_DEFINE_MKDIR_COMPAT(fn) after the definition of fn, and
 * .mkdir = V9FS_MKDIR_OP(fn) in the inode_operations.
 */
#ifdef HAVE_MKDIR_RETURNS_DENTRY

#define V9FS_MKDIR_OP(fn)		fn
#define V9FS_DEFINE_MKDIR_COMPAT(fn)

#else

#define V9FS_MKDIR_OP(fn)		fn##_compat
#define V9FS_DEFINE_MKDIR_COMPAT(fn)					\
static int fn##_compat(struct mnt_idmap *idmap, struct inode *dir,	\
		       struct dentry *dentry, umode_t mode)		\
{									\
	return PTR_ERR_OR_ZERO(fn(idmap, dir, dentry, mode));		\
}

#endif

/*
 * Inode size updates: newer kernels set the remote size through
 * netfs_write_remote_i_size() and hold i_lock around both size updates.
 * Older kernels assign netfs.remote_i_size directly and take i_lock only
 * around i_size_write() on 32-bit.
 *
 * Usage:
 *	v9fs_i_size_lock(inode);
 *	v9fs_set_remote_i_size(inode, size);
 *	v9fs_set_i_size(inode, size);
 *	v9fs_i_size_unlock(inode);
 */
#ifdef HAVE_NETFS_REMOTE_I_SIZE_ACCESSORS

static inline void v9fs_i_size_lock(struct inode *inode)
{
	spin_lock(&inode->i_lock);
}

static inline void v9fs_i_size_unlock(struct inode *inode)
{
	spin_unlock(&inode->i_lock);
}

static inline void v9fs_set_remote_i_size(struct inode *inode, loff_t size)
{
	netfs_write_remote_i_size(inode, size);
}

static inline void v9fs_set_i_size(struct inode *inode, loff_t size)
{
	i_size_write(inode, size);
}

#else

static inline void v9fs_i_size_lock(struct inode *inode) { }
static inline void v9fs_i_size_unlock(struct inode *inode) { }

static inline void v9fs_set_remote_i_size(struct inode *inode, loff_t size)
{
	netfs_inode(inode)->remote_i_size = size;
}

static inline void v9fs_set_i_size(struct inode *inode, loff_t i_size)
{
	/*
	 * 32-bit need the lock, concurrent updates could break the
	 * sequences and make i_size_read() loop forever.
	 * 64-bit updates are atomic and can skip the locking.
	 */
	if (sizeof(i_size) > sizeof(long))
		spin_lock(&inode->i_lock);
	i_size_write(inode, i_size);
	if (sizeof(i_size) > sizeof(long))
		spin_unlock(&inode->i_lock);
}

#endif

#endif /* FS_9P_COMPAT_H */
