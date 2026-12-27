-- One project's transport, between the port and the project's own cell.
type Wire = rec port fs.transport.Link, project fs.transport.Link, mark buffer fs.transport.MARK byte

fn main w Wire = fs.transport.run fs.transport.Link { clone w.port.tx, clone w.port.rx } fs.transport.Link { clone w.project.tx, clone w.project.rx } w.mark
